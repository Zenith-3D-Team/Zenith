// The Lines engine's v1-wire adapter: see lines_v2_wire.h. GPL-3.0 like the rest of Zenith.

#include "lines_v2_wire.h"
#include "lines_v2_wire_calls.h"
#include "wire_count.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <climits>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <iterator>
#include <map>
#include <unordered_map>
#include <unordered_set>

namespace lines_v2 {

namespace {

uint64_t temp_uid(); // (defined below)
static bool wall_quiet_at_stop(const Line &L, int32_t li, int32_t wall_quiet, int32_t d,
		const std::vector<char> &shift_blocks) {
	if (wall_quiet <= 0 || d <= 0 || d > wall_quiet || L.next_line == li || L.blocks.empty() ||
			(L.end == END_SINK && L.sink_free) || shift_blocks.empty() || !shift_blocks[0]) {
		return false;
	}
	const int32_t stop_wall = (Engine::sink_wall_hold && L.end == END_SINK && !L.sink_free && L.sink_wall > 0)
			? L.sink_wall : 0;
	return L.blocks.front().place <= stop_wall;
}

struct PItem {
	uint64_t uid;
	int32_t kind;
	int32_t stack;
	int32_t pos;   // in the piece
	int32_t place; // in the line
	int32_t block;
	int64_t spoil_tick = 0;
	int32_t observed_gap = 0;
	int64_t put_tick = -1;
	int32_t from_line = -1;
};

struct RItem {
	uint64_t uid;
	int32_t kind;
	int32_t pos;
	int32_t stack;
	int64_t spoil_tick = 0;
};

inline bool is_junction_obs(uint8_t type) {
	return type == OBS_HINT || type == OBS_ROW || type == OBS_HELD;
}

// A piece's items as the engine has them now, front first.
void gather(const Engine &eng, int32_t pi, std::vector<PItem> &out) {
	out.clear();
	const Piece &P = eng.pieces[pi];
	if (P.line < 0) {
		return;
	}
	const Line &L = eng.lines[P.line];
	const int32_t lo = P.off, hi = P.off + P.length;
	for (size_t b = 0; b < L.blocks.size(); ++b) {
		const Block &B = L.blocks[b];
		int32_t d = B.place;
		for (int32_t k = 0; k < B.count; ++k) {
			if (k > 0) {
				d += L.items[B.start + k].gap;
			}
			if (d >= hi) {
				return;
			}
			if (d >= lo) {
				const Item &it = L.items[B.start + k];
				out.push_back({it.uid, it.kind, it.stack, d - lo, d, int32_t(b), it.spoil_tick, it.observed_gap, it.put_tick, it.from_line});
			}
		}
	}
}

// Every item of a line: place, item, block.
void line_all(const Engine &eng, const Line &L, std::vector<PItem> &out) {
	out.clear();
	for (size_t b = 0; b < L.blocks.size(); ++b) {
		const Block &B = L.blocks[b];
		int32_t d = B.place;
		for (int32_t k = 0; k < B.count; ++k) {
			if (k > 0) {
				d += L.items[B.start + k].gap;
			}
			const Item &it = L.items[B.start + k];
			out.push_back({it.uid, it.kind, it.stack, 0, d, int32_t(b), it.spoil_tick, it.observed_gap, it.put_tick, it.from_line});
		}
	}
}

bool line_has(const Engine &eng, int32_t li, uint64_t uid) {
	if (li < 0) {
		return false;
	}
	const Line &L = eng.lines[li];
	for (size_t i = size_t(L.head); i < L.items.size(); ++i) {
		if (L.items[i].uid == uid) {
			return true;
		}
	}
	return false;
}

// Where else an item the engine should have on `li` may be: the line itself, the line it hands over into, the lines
// handing over into it. -1 none.
int32_t find_near(const Engine &eng, int32_t li, uint64_t uid) {
	if (line_has(eng, li, uid)) {
		return li;
	}
	const Line &L = eng.lines[li];
	if (L.next_line >= 0 && line_has(eng, L.next_line, uid)) {
		return L.next_line;
	}
	for (int32_t f : L.feeders) {
		if (line_has(eng, f, uid)) {
			return f;
		}
	}
	return -1;
}

Event ev_take(int64_t tick, uint64_t uid, int64_t piece, uint8_t mode = TAKE_LOCAL) {
	Event e;
	e.tick = tick;
	e.kind = EV_TAKE;
	e.mode = mode;
	e.flags = EVF_WIRE;
	e.uid = uid;
	e.piece = piece;
	return e;
}

Event ev_put(int64_t tick, int64_t piece, int32_t pos, uint64_t uid, int32_t kind, int32_t stack, int64_t spoil_tick = 0) {
	Event e;
	e.tick = tick;
	e.kind = EV_PUT;
	e.flags = EVF_WIRE;
	e.piece = piece;
	e.pos = pos;
	e.uid = uid;
	e.item_kind = kind;
	e.stack = stack;
	e.spoil_tick = spoil_tick;
	return e;
}

inline bool gap_shape_ok(uint8_t sh, bool hidden_gap) {
	return sh == SHAPE_STRAIGHT || (hidden_gap && sh == SHAPE_HIDDEN);
}

inline int32_t ring_mod(int64_t x, int32_t len) {
	if (len <= 0) {
		return int32_t(x);
	}
	int64_t m = x % int64_t(len);
	if (m < 0) {
		m += len;
	}
	return int32_t(m);
}

inline int32_t ring_shortest_delta(int64_t raw_d, int32_t len) {
	if (len <= 0) {
		return int32_t(raw_d);
	}
	int32_t m = ring_mod(raw_d, len);
	if (m > len / 2) {
		m -= len;
	}
	return m;
}

// The line made again on the engine's tick: its items with the blocks in `shift_blocks` moved by `d` (or to the line
// place `moved` gives them), those in `removed` left out, `added` (piece-relative) put in. One EV_REBUILD.
int compose(Engine &eng, int32_t li, const std::vector<char> &shift_blocks, int32_t d,
		const std::unordered_set<uint64_t> &removed, const std::vector<SnapItem> &added,
		const std::unordered_map<uint64_t, int32_t> *moved = nullptr, bool packed_permutation = false,
		bool hidden_gap = false, bool ring_wrap = false) {
	const Line &L = eng.lines[li];
	const bool wrap_ring = ring_wrap && L.next_line == li && L.length > 0;
	std::vector<PItem> all;
	line_all(eng, L, all);
	Event e;
	e.tick = eng.tick();
	e.kind = EV_REBUILD;
	e.flags = EVF_WIRE;
	e.packed_permutation = packed_permutation;
	e.piece = eng.pieces[L.pieces.front()].key;
	bool prev_unchanged = false;
	int32_t prev_place = INT32_MIN;
	for (const PItem &p : all) {
		if (removed.count(p.uid)) {
			prev_unchanged = false;
			continue;
		}
		int32_t place = p.place;
		if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
			place += d;
		}
		if (moved) {
			auto mv = moved->find(p.uid);
			if (mv != moved->end()) {
				place = mv->second;
			}
		}
		if (wrap_ring) {
			place = ring_mod(place, L.length);
		} else if (place < 0 || place >= L.length) {
			prev_unchanged = false;
			continue; // shifted off the line: gone through its end (or not on it yet)
		}
		const int32_t pi = eng.piece_at(L, place);
		if (pi < 0) {
			prev_unchanged = false;
			continue;
		}
		SnapItem s;
		s.piece = eng.pieces[pi].key;
		s.pos = place - eng.pieces[pi].off;
		s.uid = p.uid;
		s.kind = p.kind;
		s.stack = p.stack;
		s.spoil_tick = p.spoil_tick;
		const bool unchanged = (place == p.place);
		if (unchanged && prev_unchanged && p.observed_gap > 0 && p.observed_gap < GAP &&
				place - prev_place == p.observed_gap && gap_shape_ok(eng.pieces[size_t(pi)].shape, hidden_gap) &&
				eng.piece_at(L, prev_place) == pi) {
			s.observed_gap = p.observed_gap;
		}
		if (!provisional(p.uid)) {
			s.put_tick = p.put_tick;
			s.from_line = p.from_line;
		}
		s.flags = 0; // carry-over item, not directly observed
		e.snap.push_back(s);
		prev_unchanged = unchanged;
		prev_place = place;
	}
	for (const SnapItem &s : added) {
		e.snap.push_back(s);
	}
	eng.apply_now(e);
	return 1;
}

// Unknown items GAP apart from behind place `from` up to `to` into `added`, none on a piece `skip` names. How many.
template <class Skip>
int fill_unknown(const Engine &eng, const Line &L, int32_t from, int32_t to, int32_t kind, int32_t stack,
		std::vector<SnapItem> &added, Skip skip) {
	int n = 0;
	for (int32_t at = from + GAP; at + GAP <= to && at < L.length; at += GAP) {
		const int32_t P = eng.piece_at(L, at);
		if (P < 0) {
			break;
		}
		const int64_t pk = eng.pieces[size_t(P)].key;
		if (skip(pk)) {
			continue;
		}
		SnapItem s;
		s.piece = pk;
		s.pos = at - eng.pieces[size_t(P)].off;
		s.uid = temp_uid();
		s.kind = kind;
		s.stack = stack;
		added.push_back(s);
		n++;
	}
	return n;
}

// (BUS_STAND_FILL) A read with the ids and places of the one before of its piece: items only go forward, so the lane stood
// in between, and what stands without a gap touches something ahead. Where the engine has room ahead of the read's front up
// to the next item, that room is full in the game. Not when a piece on the way was read since the first of the two: that
// read says itself what is there. Nor when a circuit or frost ever stopped one of them: what stands there can touch nothing
// (ever: a stop is told at its update's tick, after the read's, and the row still stands when it ends). `it`: the read's items as they came (uid, kind, place, stack), front first.
bool stand_fill(Engine &eng, WireStats &st, int64_t key, int32_t pi, int64_t tick, const int64_t *it, int64_t n) {
	uint64_t h = 1469598103934665603ull;
	bool packed = n >= 2;
	for (int64_t q = 0; q < n; ++q) {
		h = (h ^ uint64_t(it[q * 4])) * 1099511628211ull;
		h = (h ^ uint64_t(it[q * 4 + 2])) * 1099511628211ull;
		packed = packed && (q == 0 || it[q * 4 + 2] - it[(q - 1) * 4 + 2] == GAP);
	}
	WireStats::StandSeen &seen = st.stand_seen[key];
	const WireStats::StandSeen was = seen;
	if (tick < was.tick) {
		return false;
	}
	seen = { tick, h };
	if (!packed || was.tick < 0 || was.tick >= tick || was.hash != h) {
		return false;
	}
	const Piece &P = eng.pieces[size_t(pi)];
	const Line &L = eng.lines[size_t(P.line)];
	const int32_t front = P.off + int32_t(it[2]);
	if (L.next_line == L.id) {
		return false;
	}
	std::vector<PItem> all;
	line_all(eng, L, all);
	int32_t ahead = INT32_MIN;
	bool there = false;
	for (const PItem &p : all) {
		if (p.place < front) {
			ahead = std::max(ahead, p.place);
		}
		there = there || (p.place == front && p.uid == uint64_t(it[0]));
	}
	if (!there || ahead == INT32_MIN || front - ahead < 2 * GAP) {
		return false;
	}
	std::vector<SnapItem> added;
	bool not_known = P.stopped || st.stand_stops.count(key) > 0;
	const int k = fill_unknown(eng, L, front - GAP * ((front - ahead) / GAP), front, int32_t(it[1]), int32_t(it[3]), added, [&](int64_t pk) {
		auto r = st.stand_seen.find(pk);
		const int32_t q = eng.piece_index(pk);
		not_known = not_known || (pk != key && r != st.stand_seen.end() && r->second.tick > was.tick) ||
				st.stand_stops.count(pk) > 0 || (q >= 0 && eng.pieces[size_t(q)].stopped);
		return false;
	});
	if (k == 0 || not_known) {
		return false;
	}
	compose(eng, P.line, {}, 0, {}, added);
	st.stand_fills++;
	st.stand_fill_items += k;
	return true;
}

// Whether line `li` is a splitter input (END_SPLIT) or feeds one through END_NEXT hops (joined bus chains only;
// excludes rings, END_DEAD, END_SINK, and END_SIDE side-loads).
bool is_splitter_chain(const Engine &eng, int32_t li) {
	int32_t cur = li;
	for (int hops = 0; hops < 16 && cur >= 0 && size_t(cur) < eng.lines.size(); ++hops) {
		const Line &C = eng.lines[size_t(cur)];
		if (C.end == END_SPLIT) {
			return true;
		}
		if (C.end != END_NEXT || C.next_line == cur || C.next_line == li) {
			return false;
		}
		cur = C.next_line;
	}
	return false;
}

// (--belt-v2-shift=tail, the default; on a ring only: there one block can go all round, so a read near its cut moved
// items the read agrees with; on an open line the whole block measured better) A shift moves only the part of its
// block from `from` (a line place) back: the items the read put right and the ones behind them; items ahead stay.
// Returns the line places to compose with (`moved`); `shift_blocks` cleared.
void shift_tail(Engine &eng, const Line &L, std::vector<char> &shift_blocks, int32_t d, int32_t from,
		std::unordered_map<uint64_t, int32_t> &moved) {
	std::vector<PItem> all;
	line_all(eng, L, all);
	for (const PItem &p : all) {
		if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)] && p.place >= from) {
			moved[p.uid] = p.place + d;
		}
	}
	shift_blocks.clear();
}

// (--belt-v2-shift-keep, the default; open lines) A shift moves its blocks' items, but not the ones another read of
// the same update covers (that read puts them right itself, at its own tick): the part of the blocks between the
// nearest such item ahead of the read's items and the nearest behind them moves, the rest stays. No covered item in
// the blocks: the whole blocks (as before). `lo` / `hi`: the engine places of the read's own items. Returns whether
// anything was left out; `moved` gets the places to compose with and `shift_blocks` is cleared when it was.
bool shift_span(Engine &eng, const Line &L, std::vector<char> &shift_blocks, int32_t d, int32_t lo, int32_t hi,
		const std::unordered_set<uint64_t> &covered, const std::unordered_set<uint64_t> &own,
		std::unordered_map<uint64_t, int32_t> &moved, bool no_stack = false, int64_t *clamped_out = nullptr,
		int32_t piece_lo = -1, int32_t piece_hi = -1) {
	std::vector<PItem> all;
	line_all(eng, L, all);
	int32_t ahead = INT32_MIN, behind = INT32_MAX;
	for (const PItem &p : all) {
		if (p.block < 0 || size_t(p.block) >= shift_blocks.size() || !shift_blocks[size_t(p.block)]) {
			continue;
		}
		if (!covered.count(p.uid) || own.count(p.uid)) {
			continue;
		}
		if (piece_lo >= 0 && p.place >= piece_lo && p.place < piece_hi) {
			continue;
		}
		if (p.place < lo) {
			ahead = std::max(ahead, p.place);
		} else if (p.place > hi) {
			behind = std::min(behind, p.place);
		}
	}
	if (ahead == INT32_MIN && behind == INT32_MAX) {
		return false;
	}
	std::vector<size_t> idxs;
	idxs.reserve(all.size());
	for (size_t i = 0; i < all.size(); ++i) {
		const PItem &p = all[i];
		if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)] && p.place > ahead &&
				p.place < behind) {
			idxs.push_back(i);
		}
	}
	if (!no_stack) {
		for (size_t i : idxs) {
			moved[all[i].uid] = all[i].place + d;
		}
	} else if (d < 0 && ahead != INT32_MIN) {
		int32_t floor_p = ahead + GAP;
		for (size_t i : idxs) {
			const PItem &p = all[i];
			int32_t np = p.place + d;
			if (!own.count(p.uid) && np < floor_p) {
				np = std::min(p.place, floor_p);
				if (clamped_out) {
					(*clamped_out)++;
				}
			}
			moved[p.uid] = np;
			floor_p = std::max(floor_p, np + GAP);
		}
	} else if (d > 0 && behind != INT32_MAX) {
		int32_t ceil_p = behind - GAP;
		for (size_t k = idxs.size(); k-- > 0;) {
			const PItem &p = all[idxs[k]];
			int32_t np = p.place + d;
			if (!own.count(p.uid) && np > ceil_p) {
				np = std::max(p.place, ceil_p);
				if (clamped_out) {
					(*clamped_out)++;
				}
			}
			moved[p.uid] = np;
			ceil_p = std::min(ceil_p, np - GAP);
		}
	} else {
		for (size_t i : idxs) {
			moved[all[i].uid] = all[i].place + d;
		}
	}
	shift_blocks.clear();
	return true;
}

// (--belt-v2-shift-run, round 8; open lines) A shift moves only the run of items around the read's own (engine places lo
// .. hi) whose neighbours are at most GAP + |d| apart: an item further off was not held or pushed by what moved the read's
// items (on a sparse moving line, one block, a late put next to one item shifted every item of the line, and the next
// read of another piece shifted them back: the drill line's +-16..168 whole-line shifts). `moved` keeps only the run.
void shift_run(Engine &eng, const Line &L, int32_t d, int32_t lo, int32_t hi, std::unordered_map<uint64_t, int32_t> &moved,
		WireStats &st, int32_t ring_len = 0) {
	std::vector<PItem> all;
	line_all(eng, L, all);
	const int32_t reach = GAP + (d < 0 ? -d : d);
	// (BUS_SHIFT_TOUCH) behind a shift towards the end: only what stood against the items read
	const int32_t reach_back = d < 0 && (st.bus_fix & BUS_SHIFT_TOUCH) ? GAP + 2 : reach;
	int32_t a = -1, b = -1;
	for (size_t q = 0; q < all.size(); ++q) {
		if (all[q].place >= lo && all[q].place <= hi && moved.count(all[q].uid)) {
			if (a < 0) {
				a = int32_t(q);
			}
			b = int32_t(q);
		}
	}
	if (a < 0) {
		return;
	}
	const int32_t n = int32_t(all.size());
	if (ring_len > 0 && n > 1) {
		std::vector<char> in_run(size_t(n), 0);
		for (int32_t q = a; q <= b; ++q) {
			if (moved.count(all[size_t(q)].uid)) {
				in_run[size_t(q)] = 1;
			}
		}
		int32_t cur = a;
		while (true) {
			const int32_t prev = (cur + n - 1) % n;
			if (in_run[size_t(prev)] || !moved.count(all[size_t(prev)].uid)) {
				break;
			}
			const int64_t gap = (prev < cur)
					? int64_t(all[size_t(cur)].place) - int64_t(all[size_t(prev)].place)
					: int64_t(all[size_t(cur)].place) + int64_t(ring_len) - int64_t(all[size_t(prev)].place);
			if (gap > reach) {
				break;
			}
			in_run[size_t(prev)] = 1;
			cur = prev;
		}
		cur = b;
		while (true) {
			const int32_t next = (cur + 1) % n;
			if (in_run[size_t(next)] || !moved.count(all[size_t(next)].uid)) {
				break;
			}
			const int64_t gap = (next > cur)
					? int64_t(all[size_t(next)].place) - int64_t(all[size_t(cur)].place)
					: int64_t(all[size_t(next)].place) + int64_t(ring_len) - int64_t(all[size_t(cur)].place);
			if (gap > reach) {
				break;
			}
			in_run[size_t(next)] = 1;
			cur = next;
		}
		size_t before = moved.size();
		std::unordered_map<uint64_t, int32_t> keep;
		for (int32_t q = 0; q < n; ++q) {
			if (in_run[size_t(q)]) {
				auto it = moved.find(all[size_t(q)].uid);
				if (it != moved.end()) {
					keep.insert(*it);
				}
			}
		}
		moved.swap(keep);
		if (moved.size() < before) {
			st.shift_runs_cut++;
		}
		return;
	}
	while (a > 0 && moved.count(all[size_t(a) - 1].uid) && all[size_t(a)].place - all[size_t(a) - 1].place <= reach) {
		a--;
	}
	while (b + 1 < int32_t(all.size()) && moved.count(all[size_t(b) + 1].uid) &&
			all[size_t(b) + 1].place - all[size_t(b)].place <= reach_back) {
		b++;
	}
	if (reach_back != reach && b + 1 < int32_t(all.size()) && moved.count(all[size_t(b) + 1].uid) &&
			all[size_t(b) + 1].place - all[size_t(b)].place <= reach) {
		st.shifts_touch++;
	}
	size_t before = moved.size();
	std::unordered_map<uint64_t, int32_t> keep;
	for (int32_t q = a; q <= b; ++q) {
		auto it = moved.find(all[size_t(q)].uid);
		if (it != moved.end()) {
			keep.insert(*it);
		}
	}
	moved.swap(keep);
	if (moved.size() < before) {
		st.shift_runs_cut++;
	}
}

// (--belt-v2-ring-shift=own) A ring's shift keeps only the read's own items (engine places lo .. hi) in `moved`.
void ring_own(Engine &eng, const Line &L, int32_t lo, int32_t hi, std::unordered_map<uint64_t, int32_t> &moved,
		WireStats &st) {
	std::vector<PItem> all;
	line_all(eng, L, all);
	size_t before = moved.size();
	std::unordered_map<uint64_t, int32_t> keep;
	for (const PItem &p : all) {
		if (p.place >= lo && p.place <= hi) {
			auto it = moved.find(p.uid);
			if (it != moved.end()) {
				keep.insert(*it);
			}
		}
	}
	moved.swap(keep);
	if (moved.size() < before) {
		st.ring_shifts_cut++;
	}
}

// (rewrite log, the truth log's `rw` form: [tick, lane key, cause, result 0, n before, n after, (uid, pos) ...]) Every
// piece of line li whose items a correction changed, before -> after. Cause 10 + the outcome (11 port, 12 shift, 13
// whole line), so the harness can count corrections that changed lanes the game left untouched as it does v1's.
struct RwCoalEntry {
	int64_t tick = 0;
	int64_t key = 0;
	int64_t cause = 0;
	std::vector<std::pair<int64_t, int32_t>> before;
	std::vector<std::pair<int64_t, int32_t>> after;
};

struct RwCoalBuf {
	std::vector<RwCoalEntry> entries;
	std::map<std::pair<int64_t, int64_t>, size_t> index;
	void clear() {
		entries.clear();
		index.clear();
	}
	void push(int64_t tick, int64_t key, int64_t cause,
			const std::vector<std::pair<int64_t, int32_t>> &bv,
			const std::vector<std::pair<int64_t, int32_t>> &av) {
		const std::pair<int64_t, int64_t> ck = { tick, key };
		auto it = index.find(ck);
		if (it == index.end()) {
			index[ck] = entries.size();
			entries.push_back({ tick, key, cause, bv, av });
		} else {
			entries[it->second].cause = cause;
			entries[it->second].after = av;
		}
	}
	void flush(std::vector<int64_t> &rw) {
		for (const RwCoalEntry &en : entries) {
			if (en.before == en.after) {
				continue;
			}
			rw.push_back(en.tick);
			rw.push_back(en.key);
			rw.push_back(en.cause);
			rw.push_back(0);
			rw.push_back(int64_t(en.before.size()));
			rw.push_back(int64_t(en.after.size()));
			for (const auto &e : en.before) {
				rw.push_back(e.first);
				rw.push_back(e.second);
			}
			for (const auto &e : en.after) {
				rw.push_back(e.first);
				rw.push_back(e.second);
			}
		}
		clear();
	}
};

void log_rewrites(const Engine &eng, int32_t li, const std::vector<PItem> &before, int64_t tick, uint8_t outcome,
		WireStats &st, const std::vector<PItem> *after_at = nullptr, RwCoalBuf *coal = nullptr) {
	const Line &L = eng.lines[li];
	std::vector<PItem> after;
	if (after_at) {
		after = *after_at; // (backdate batch) the line on the read's tick, from its history
	} else {
		line_all(eng, L, after);
	}
	std::map<int64_t, std::vector<std::pair<int64_t, int32_t>>> b, a;
	auto put = [&](const std::vector<PItem> &v, std::map<int64_t, std::vector<std::pair<int64_t, int32_t>>> &m) {
		for (const PItem &p : v) {
			const int32_t pi = eng.piece_at(L, p.place);
			if (pi >= 0) {
				m[eng.pieces[pi].key].push_back({int64_t(p.uid), p.place - eng.pieces[pi].off});
			}
		}
	};
	put(before, b);
	put(after, a);
	std::vector<int64_t> keys;
	for (const auto &kv : b) {
		keys.push_back(kv.first);
	}
	for (const auto &kv : a) {
		if (!b.count(kv.first)) {
			keys.push_back(kv.first);
		}
	}
	static const std::vector<std::pair<int64_t, int32_t>> none;
	for (int64_t k : keys) {
		auto bi = b.find(k), ai = a.find(k);
		const auto &bv = bi == b.end() ? none : bi->second;
		const auto &av = ai == a.end() ? none : ai->second;
		if (bv == av) {
			continue;
		}
		if (coal && st.rw_coalesce) {
			coal->push(tick, k, 10 + int64_t(outcome), bv, av);
			continue;
		}
		st.rw.push_back(tick);
		st.rw.push_back(k);
		st.rw.push_back(10 + int64_t(outcome));
		st.rw.push_back(0);
		st.rw.push_back(int64_t(bv.size()));
		st.rw.push_back(int64_t(av.size()));
		for (const auto &e : bv) {
			st.rw.push_back(e.first);
			st.rw.push_back(e.second);
		}
		for (const auto &e : av) {
			st.rw.push_back(e.first);
			st.rw.push_back(e.second);
		}
	}
}

struct Ob {
	uint8_t type;
	int64_t piece;
	int64_t tick;
	int64_t at; // first number after the tick
	int64_t n;  // OBS_READ: items
};

// ---- M2, track B: the junction evidence (M2-PLAN.md section 4) ----

struct Loc {
	int32_t line = -1;
	int32_t place = -1;
	int32_t kind = 0;
	int32_t stack = 1;
	int64_t put_tick = -1;
	int32_t from_line = -1;
	int32_t index = -1; // 0 = the line's front item
};

// Where an item is on line li (front first), line place included.
bool find_in_line(const Engine &eng, int32_t li, uint64_t uid, Loc &out) {
	if (li < 0) {
		return false;
	}
	const Line &L = eng.lines[size_t(li)];
	int32_t idx = 0;
	for (size_t b = 0; b < L.blocks.size(); ++b) {
		const Block &B = L.blocks[b];
		int32_t d = B.place;
		for (int32_t k = 0; k < B.count; ++k, ++idx) {
			if (k > 0) {
				d += L.items[size_t(B.start + k)].gap;
			}
			const Item &it = L.items[size_t(B.start + k)];
			if (it.uid == uid) {
				out.line = li;
				out.place = d;
				out.kind = it.kind;
				out.stack = it.stack;
				out.put_tick = it.put_tick;
				out.from_line = it.from_line;
				out.index = idx;
				return true;
			}
		}
	}
	return false;
}

struct SideLines {
	int32_t in[2] = {-1, -1};
	int32_t out[2] = {-1, -1};
};

SideLines side_lines(const Engine &eng, const WireJunction &J) {
	SideLines s;
	for (int h = 0; h < 2; ++h) {
		s.in[h] = J.in_key[h] >= 0 ? eng.line_of_piece(J.in_key[h]) : -1;
		s.out[h] = J.out_key[h] >= 0 ? eng.line_of_piece(J.out_key[h]) : -1;
	}
	return s;
}

// Only two identified output items can prove a material swap. When the new input
// front also implies a crossing, don't replace that evidence with a free route.
int8_t paired_output(const Engine &eng, const SideLines &sl, const int64_t *flat,
		const std::vector<Ob> &obs, size_t oi, int h) {
	if (sl.in[1 - h] < 0 || sl.out[0] < 0 || sl.out[1] < 0) {
		return -1;
	}
	const Line &a = eng.lines[size_t(sl.in[h])];
	const Line &b = eng.lines[size_t(sl.in[1 - h])];
	if (!a.count() || !b.count() || a.items[a.head].kind == b.items[b.head].kind) {
		return -1;
	}
	// emit_hints sends the output tails first, then repeats the same input
	// fronts for each older pair. All rows describe a single observation.
	const Ob &sample = obs[oi];
	for (size_t i = oi + 1; i > 0; --i) {
		const Ob &row = obs[i - 1];
		if (row.type != OBS_HINT || row.tick != sample.tick || row.piece != sample.piece ||
				flat[row.at + 2] != flat[sample.at + 2] || flat[row.at + 3] != flat[sample.at + 3]) {
			break;
		}
		const int64_t *ids = flat + row.at;
		for (int8_t k = 0; k < 2; ++k) {
			if (ids[k] > 0 && ids[1 - k] > 0 && uint64_t(ids[k]) == a.items[a.head].uid &&
					uint64_t(ids[1 - k]) == b.items[b.head].uid) {
				return k;
			}
		}
	}
	return -1;
}

// find_near() widened to the lines a junction joins to li's front or back piece (the two inputs and the two outputs of
// the side li is an input or an output of).
int32_t find_near_j(const Engine &eng, const WireStats &st, int32_t li, uint64_t uid) {
	const int32_t at = find_near(eng, li, uid);
	const Line &L = eng.lines[size_t(li)];
	if (at < 0 && L.end == END_SIDE && L.jn >= 0 && size_t(L.jn) < eng.joins.size()) {
		// (--belt-v2-ug-join, --belt-v2-side-back) let onto the main lane by the rule, but the game's read has it on the side lane still: it
		// comes from there, else the put is refused and the main lane's own read then takes the only one
		const SideJoin &J = eng.joins[size_t(L.jn)];
		if ((Engine::side_back || J.mode == MODE_UG_IN || J.mode == MODE_UG_OUT) && J.main_line >= 0 && line_has(eng, J.main_line, uid)) {
			return J.main_line;
		}
	}
	if (at >= 0 || st.junc.empty()) {
		return at;
	}
	const int32_t ends[2] = { L.pieces.front(), L.pieces.back() };
	for (int32_t pi : ends) {
		auto it = st.jrole.find(eng.pieces[size_t(pi)].key);
		if (it == st.jrole.end()) {
			continue;
		}
		const SideLines sl = side_lines(eng, st.junc[size_t(it->second.first)]);
		for (int32_t cand : { sl.in[0], sl.in[1], sl.out[0], sl.out[1] }) {
			if (cand >= 0 && cand != li && line_has(eng, cand, uid)) {
				return cand;
			}
		}
	}
	return -1;
}

static int64_t pf_fp_mix(int64_t h, int64_t v) {
	constexpr int64_t FP_MOD = 2147483647LL;
	constexpr int64_t FP_MUL = 65599LL;
	int64_t x = v % FP_MOD;
	if (x < 0) {
		x += FP_MOD;
	}
	return (h * FP_MUL + x + 1) % FP_MOD;
}

static bool pf_check_matches(int64_t piece_key, int64_t tick, const std::vector<PItem> &E,
		int64_t pf_total, int64_t pf_mid_pos, int64_t pf_hash, bool allow_prov = false) {
	int64_t total_stacks = 0;
	for (const PItem &e : E) {
		total_stacks += std::max<int64_t>(1, e.stack);
	}
	if (pf_total >= 0 && total_stacks != pf_total) {
		return false;
	}
	if (pf_mid_pos >= 0) {
		if (E.size() < 3) {
			return false;
		}
		const int64_t m = int64_t(E.size() - 2);
		const int64_t mid_idx = 1 + ((((tick + piece_key) % m) + m) % m);
		if (E[size_t(mid_idx)].pos != pf_mid_pos) {
			return false;
		}
	}
	if (pf_hash != 0 && !E.empty()) {
		int64_t h = 18652614LL;
		for (const PItem &e : E) {
			if (provisional(e.uid)) {
				if (allow_prov) {
					return true;
				}
				return false;
			}
			h = pf_fp_mix(h, e.pos);
			h = pf_fp_mix(h, int64_t(e.uid));
			h = pf_fp_mix(h, e.kind);
			h = pf_fp_mix(h, std::min<int64_t>(std::max<int64_t>(e.stack, 1), 4));
		}
		if (h == 0) {
			h = 1;
		}
		if (h != pf_hash) {
			return false;
		}
	}
	return true;
}

static bool line_end_backed(const Engine &eng, int32_t li, int64_t now) {
	int32_t cur = li;
	int32_t visited[8] = { -1, -1, -1, -1, -1, -1, -1, -1 };
	for (int hops = 0; hops < 8 && cur >= 0 && size_t(cur) < eng.lines.size(); ++hops) {
		for (int v = 0; v < hops; ++v) {
			if (visited[v] == cur) {
				return false;
			}
		}
		visited[hops] = cur;
		const Line &C = eng.lines[size_t(cur)];
		if (C.pieces.empty()) {
			return false;
		}
		if (C.stopped_count > 0 && eng.pieces[size_t(C.pieces.front())].stopped) {
			return true;
		}
		const bool front_full = !C.blocks.empty() && C.blocks.front().place <= GAP;
		if (C.end == END_DEAD) {
			return front_full && C.blocks.front().place == 0;
		}
		if (C.end == END_SINK) {
			return !C.sink_free || C.sink_budget == 0 || C.stand_still;
		}
		if (C.end == END_SPLIT && C.jn >= 0 && size_t(C.jn) < eng.sides.size()) {
			if (!front_full) {
				return false;
			}
			const SplitSide &NS = eng.sides[size_t(C.jn)];
			for (const Hold &nh : NS.holds[C.jn_half]) {
				if (nh.from <= now && now <= nh.until) {
					return true;
				}
			}
			return C.blocks.front().place == 0 && C.count() >= 2 &&
					(C.blocks[0].count >= 2 ? C.items[size_t(C.head) + 1].gap == GAP
											: (C.blocks.size() >= 2 && C.blocks[1].place == GAP));
		}
		if (C.end == END_SIDE && C.jn >= 0 && size_t(C.jn) < eng.joins.size()) {
			if (!front_full) {
				return false;
			}
			const SideJoin &NJ = eng.joins[size_t(C.jn)];
			for (const Hold &nh : NJ.holds) {
				if (nh.from <= now && now <= nh.until) {
					return true;
				}
			}
			return false;
		}
		if (C.end != END_NEXT || C.next_line < 0) {
			return false;
		}
		const int32_t hind = C.blocks.empty() ? -1 : (C.blocks.back().place + C.blocks.back().extent);
		if (hind < C.length - 2 * GAP && C.length > 512) {
			return false;
		}
		cur = C.next_line;
	}
	return false;
}

static bool out_line_backed(const Engine &eng, int32_t out_li, int64_t now) {
	if (out_li < 0 || size_t(out_li) >= eng.lines.size()) {
		return false;
	}
	const Line &OL = eng.lines[size_t(out_li)];
	if (OL.pieces.empty()) {
		return false;
	}
	if (OL.stopped_count > 0 && eng.pieces[size_t(OL.pieces.back())].stopped) {
		return true;
	}
	if (OL.blocks.empty()) {
		return false;
	}
	const int32_t hind = OL.blocks.back().place + OL.blocks.back().extent;
	if (hind < OL.length - 2 * GAP && OL.length > 512) {
		return false;
	}
	return line_end_backed(eng, out_li, now);
}

static bool side_output_backed(const Engine &eng, const SplitSide &S, int half, int64_t now) {
	if (S.filter != 0 && half >= 0 && half <= 1 && S.in_line[half] >= 0) {
		const Line &IL = eng.lines[size_t(S.in_line[half])];
		if (IL.count() > 0) {
			const int fh = S.out_prio >= 0 ? S.out_prio : 0;
			const int target = eng.filter_takes(S.filter, IL.items[size_t(IL.head)].kind, IL.items[size_t(IL.head)].uid) ? fh : 1 - fh;
			return S.out_line[target] >= 0 && out_line_backed(eng, S.out_line[target], now);
		}
	}
	if (S.out_prio >= 0) {
		const int32_t pri = S.out_line[S.out_prio];
		const int32_t sec = S.out_line[1 - S.out_prio];
		if (pri >= 0 && !out_line_backed(eng, pri, now)) {
			return false;
		}
		if (sec >= 0 && !out_line_backed(eng, sec, now)) {
			return false;
		}
		return pri >= 0 || sec >= 0;
	}
	bool any = false;
	for (int oh = 0; oh < 2; ++oh) {
		if (S.out_line[oh] >= 0) {
			any = true;
			if (!out_line_backed(eng, S.out_line[oh], now)) {
				return false;
			}
		}
	}
	return any;
}

static bool out_line_free_flowing(const Engine &eng, int32_t out_li, int64_t now) {
	if (out_li < 0 || size_t(out_li) >= eng.lines.size()) {
		return false;
	}
	const Line &OL = eng.lines[size_t(out_li)];
	if (OL.pieces.empty() || OL.length <= 0) {
		return false;
	}
	if (OL.end == END_OBSERVED || OL.end == END_DEAD) {
		return false;
	}
	if (OL.stopped_count > 0 && eng.pieces[size_t(OL.pieces.back())].stopped) {
		return false;
	}
	if (OL.bp.computed_tick >= 0 && (OL.bp.blocked || OL.bp.uncertain)) {
		return false;
	}
	if (OL.blocks.empty()) {
		return true;
	}
	const int32_t hind = OL.blocks.back().place + OL.blocks.back().extent;
	if (OL.length - (hind + GAP) <= 0) {
		return false;
	}
	return !out_line_backed(eng, out_li, now);
}

static bool side_target_free_flowing(const Engine &eng, const SplitSide &S, int half, uint64_t front_uid, int64_t now) {
	if (S.mode == MODE_OBSERVED || S.pred.topo_gen != eng.topo_gen()) {
		return false;
	}
	if (S.filter != 0) {
		if (half < 0 || half > 1 || S.in_line[half] < 0 || size_t(S.in_line[half]) >= eng.lines.size()) {
			return false;
		}
		const Line &IL = eng.lines[size_t(S.in_line[half])];
		int32_t kind = 0;
		for (size_t i = size_t(IL.head); i < IL.items.size() && i < size_t(IL.head) + 17; ++i) {
			if (IL.items[i].uid == front_uid) {
				kind = IL.items[i].kind;
				break;
			}
		}
		if (kind == 0) {
			return false;
		}
		const int fh = S.out_prio >= 0 ? S.out_prio : 0;
		const int target = eng.filter_takes(S.filter, kind, front_uid) ? fh : (1 - fh);
		return out_line_free_flowing(eng, S.out_line[target], now);
	}
	if (S.out_prio >= 0) {
		const int pri = S.out_prio & 1;
		return out_line_free_flowing(eng, S.out_line[pri], now) ||
				out_line_free_flowing(eng, S.out_line[1 - pri], now);
	}
	bool any_valid = false;
	for (int oh = 0; oh < 2; ++oh) {
		if (S.out_line[oh] >= 0) {
			any_valid = true;
			if (!out_line_free_flowing(eng, S.out_line[oh], now)) {
				return false;
			}
		}
	}
	return any_valid;
}

static bool is_splitter_output_line(const Engine &eng, const WireStats &st, int32_t li) {
	if (li < 0 || size_t(li) >= eng.lines.size()) {
		return false;
	}
	const Line &L = eng.lines[size_t(li)];
	if (L.pieces.empty()) {
		return false;
	}
	auto jr = st.jrole.find(eng.pieces[size_t(L.pieces.back())].key);
	return jr != st.jrole.end() && jr->second.second >= 2;
}

static void fill_read_snaps(const Engine &eng, int32_t pi, int64_t piece_key, const std::vector<RItem> &R,
		const std::vector<PItem> &E, const std::vector<PItem> &all, const std::unordered_map<uint64_t, int32_t> &lmap,
		int32_t lo, int32_t hi, std::vector<SnapItem> &out, bool hidden_gap = false) {
	out.clear();
	out.reserve(R.size());
	for (const RItem &r : R) {
		SnapItem sn;
		sn.piece = piece_key;
		sn.pos = r.pos;
		sn.uid = r.uid;
		sn.kind = r.kind;
		sn.stack = r.stack;
		sn.spoil_tick = r.spoil_tick;
		sn.flags = SNAP_OBSERVED;
		if (!provisional(r.uid)) {
			auto lit = lmap.find(r.uid);
			if (lit != lmap.end()) {
				const PItem &prev = all[size_t(lit->second)];
				if (prev.kind == r.kind && prev.stack == r.stack) {
					sn.put_tick = prev.put_tick;
					sn.from_line = prev.from_line;
				}
			}
		}
		out.push_back(sn);
	}
	if (gap_shape_ok(eng.pieces[size_t(pi)].shape, hidden_gap)) {
		if (int32_t(R.size()) > (hi - lo + GAP - 1) / GAP) {
			for (size_t q = 1; q < out.size(); ++q) {
				const int32_t gap = out[q].pos - out[q - 1].pos;
				if (gap > 0 && gap < GAP) {
					out[q].observed_gap = gap;
				}
			}
		} else if (E.size() >= 2 && out.size() >= 2) {
			for (size_t q = 1; q < out.size(); ++q) {
				const int32_t gap = out[q].pos - out[q - 1].pos;
				if (gap <= 0 || gap >= GAP) {
					continue;
				}
				for (size_t eq = 1; eq < E.size(); ++eq) {
					if (E[eq].uid == out[q].uid && E[eq - 1].uid == out[q - 1].uid &&
							E[eq].observed_gap == gap) {
						out[q].observed_gap = gap;
						break;
					}
				}
			}
		}
	}
}

static void push_ask_leveled(WireStats &st, int64_t key, uint8_t level) {
	if (key < 0) {
		return;
	}
	for (size_t i = st.asks_leveled.size(); i > 0 && st.asks_leveled.size() - i < 32; --i) {
		if (st.asks_leveled[i - 1].first == key) {
			if (level > st.asks_leveled[i - 1].second) {
				st.asks_leveled[i - 1].second = level;
			}
			return;
		}
	}
	st.asks_leveled.push_back({ key, level });
}

static void queue_same_line_ask(WireStats &st, int64_t key) {
	for (size_t i = st.asks.size(); i > 0 && st.asks.size() - i < 16; --i) {
		if (st.asks[i - 1] == key) {
			return;
		}
	}
	st.asks.push_back(key);
}

// Relocate displaced authoritative UIDs onto contiguous same-kind unread pieces Q on the same line (zero temp_uid).
static void handle_same_line_case_b(Engine &eng, WireStats &st, int32_t li, int64_t tick,
		int32_t lo, int32_t hi, const std::vector<RItem> &R, const std::unordered_set<uint64_t> &rset,
		std::vector<PItem> &all, std::unordered_map<uint64_t, int32_t> &lmap,
		const std::unordered_map<uint64_t, int32_t> *moved,
		std::unordered_set<uint64_t> *removed, int &events,
		const std::unordered_set<int64_t> *batch_read_keys = nullptr,
		std::unordered_set<int32_t> *keep_qpis = nullptr) {
	const Line &L = eng.lines[size_t(li)];
	struct Stolen {
		int32_t idx;
		int32_t qpi;
		uint64_t uid;
		int32_t kind;
		int32_t stack;
	};
	std::vector<Stolen> stolen;
	std::vector<int32_t> qpis;
	for (const RItem &r : R) {
		auto it = lmap.find(r.uid);
		if (it == lmap.end()) {
			continue;
		}
		const PItem &p = all[size_t(it->second)];
		if (p.place >= lo && p.place < hi) {
			continue;
		}
		const int32_t qpi = eng.piece_at(L, p.place);
		stolen.push_back({ it->second, qpi, p.uid, p.kind, p.stack });
		if (qpi >= 0 && std::find(qpis.begin(), qpis.end(), qpi) == qpis.end()) {
			qpis.push_back(qpi);
		}
	}
	if (stolen.empty()) {
		return;
	}
	std::vector<PItem> displaced;
	for (const PItem &p : all) {
		if (p.place >= lo && p.place < hi && p.uid != 0 && !provisional(p.uid) &&
				!rset.count(p.uid) && (!moved || !moved->count(p.uid))) {
			displaced.push_back(p);
		}
	}
	if (displaced.empty() && (!st.same_line_keep || !keep_qpis)) {
		return;
	}
	std::vector<char> used(displaced.size(), 0);
	bool any_relabeled = false;
	for (int32_t qpi : qpis) {
		const Piece &Q = eng.pieces[size_t(qpi)];
		if (Q.shape == SHAPE_HIDDEN) {
			continue;
		}
		const int32_t qlo = Q.off, qhi = qlo + Q.length;
		std::vector<int32_t> qidxs;
		for (size_t i = 0; i < all.size(); ++i) {
			if (all[i].place >= qlo && all[i].place < qhi) {
				qidxs.push_back(int32_t(i));
			}
		}
		if (qidxs.empty()) {
			continue;
		}
		const int32_t qkind = all[size_t(qidxs[0])].kind;
		const int32_t qstack = all[size_t(qidxs[0])].stack;
		bool packed_same = true;
		for (size_t j = 0; j < qidxs.size(); ++j) {
			const PItem &qi = all[size_t(qidxs[j])];
			if (qi.kind != qkind || qi.stack != qstack) {
				packed_same = false;
				break;
			}
			if (j > 0 && qi.place - all[size_t(qidxs[j - 1])].place > GAP + 16) {
				packed_same = false;
				break;
			}
		}
		if (!packed_same) {
			continue;
		}
		const bool q_unread = !batch_read_keys || batch_read_keys->count(Q.key) == 0;
		int32_t q_stolen_total = 0;
		for (const Stolen &s : stolen) {
			if (s.qpi == qpi && s.kind == qkind && s.stack == qstack) {
				q_stolen_total++;
			}
		}
		bool q_relabeled = false;
		bool q_keep_needed = false;
		for (const Stolen &s : stolen) {
			if (s.qpi != qpi || s.kind != qkind || s.stack != qstack) {
				continue;
			}
			bool matched_d = false;
			bool relabeled_s = false;
			for (size_t di = 0; di < displaced.size(); ++di) {
				if (!used[di] && displaced[di].kind == s.kind && displaced[di].stack == s.stack) {
					matched_d = true;
					if (JunctionCalls::relabel(eng, tick, Q.key, s.uid, displaced[di].uid)) {
						used[di] = 1;
						events++;
						any_relabeled = true;
						q_relabeled = true;
						relabeled_s = true;
						if (removed) {
							removed->erase(displaced[di].uid);
							removed->insert(s.uid);
						}
					}
					break;
				}
			}
			if (!matched_d && !relabeled_s && st.same_line_keep && keep_qpis && q_unread &&
					L.end != END_SINK && L.next_line != li && !provisional(s.uid) && q_stolen_total < int32_t(qidxs.size())) {
				keep_qpis->insert(qpi);
				q_keep_needed = true;
			}
		}
		if (q_relabeled || q_keep_needed) {
			queue_same_line_ask(st, Q.key);
			if (q_keep_needed) {
				push_ask_leveled(st, Q.key, 5);
			}
		}
	}
	if (any_relabeled) {
		line_all(eng, eng.lines[size_t(li)], all);
		lmap.clear();
		for (size_t i = 0; i < all.size(); ++i) {
			if (all[i].uid != 0) {
				lmap[all[i].uid] = int32_t(i);
			}
		}
	}
}

// Try contiguous packed run spanning [Q, P] with mode-voted integer slot shift k.
static bool try_same_line_packed_case_a(Engine &eng, WireStats &st, int32_t li, int32_t pi, int64_t piece_key,
		int64_t tick, int32_t lo, int32_t hi, const std::vector<RItem> &R, const std::unordered_set<uint64_t> &rset,
		const std::vector<PItem> &E, std::vector<PItem> &all, std::unordered_map<uint64_t, int32_t> &lmap, int &events,
		const std::unordered_set<int64_t> *batch_read_keys = nullptr) {
	const Line &L = eng.lines[size_t(li)];
	if (all.size() < 2 || R.empty()) {
		return false;
	}
	std::vector<int32_t> stolen_idxs;
	std::vector<int32_t> qpis;
	for (const RItem &r : R) {
		auto it = lmap.find(r.uid);
		if (it == lmap.end()) {
			continue;
		}
		const PItem &p = all[size_t(it->second)];
		if (p.place >= lo && p.place < hi) {
			continue;
		}
		stolen_idxs.push_back(it->second);
		const int32_t qpi = eng.piece_at(L, p.place);
		if (qpi >= 0 && std::find(qpis.begin(), qpis.end(), qpi) == qpis.end()) {
			qpis.push_back(qpi);
		}
	}
	if (stolen_idxs.empty()) {
		return false;
	}
	int32_t min_idx = INT32_MAX, max_idx = INT32_MIN;
	for (int32_t si : stolen_idxs) {
		min_idx = std::min(min_idx, si);
		max_idx = std::max(max_idx, si);
	}
	bool has_on_p = false;
	for (size_t i = 0; i < all.size(); ++i) {
		if (all[i].place >= lo && all[i].place < hi) {
			has_on_p = true;
			min_idx = std::min(min_idx, int32_t(i));
			max_idx = std::max(max_idx, int32_t(i));
		}
	}
	if (!has_on_p) {
		return false;
	}
	for (int32_t qpi : qpis) {
		const Piece &Q = eng.pieces[size_t(qpi)];
		const int32_t qlo = Q.off, qhi = qlo + Q.length;
		for (size_t i = 0; i < all.size(); ++i) {
			if (all[i].place >= qlo && all[i].place < qhi) {
				min_idx = std::min(min_idx, int32_t(i));
				max_idx = std::max(max_idx, int32_t(i));
			}
		}
	}
	const int32_t sub_len = max_idx - min_idx + 1;
	if (sub_len < 2 || sub_len > 64) {
		return false;
	}
	const int32_t rk = all[size_t(min_idx)].kind;
	const int32_t rs = all[size_t(min_idx)].stack;
	for (int32_t i = min_idx; i <= max_idx; ++i) {
		if (all[size_t(i)].uid == 0 || all[size_t(i)].kind != rk || all[size_t(i)].stack != rs) {
			return false;
		}
		if (i > min_idx && all[size_t(i)].place - all[size_t(i - 1)].place > GAP + 2) {
			return false;
		}
	}
	std::unordered_map<int32_t, int32_t> votes;
	for (const RItem &r : R) {
		if (r.kind != rk || r.stack != rs) {
			return false;
		}
		auto it = lmap.find(r.uid);
		if (it == lmap.end() || it->second < min_idx || it->second > max_idx) {
			continue;
		}
		const int32_t src = it->second;
		const int32_t target_p = lo + r.pos;
		int32_t best_dst = -1, best_err = GAP / 2 + 1;
		for (int32_t i = min_idx; i <= max_idx; ++i) {
			if (all[size_t(i)].place >= lo && all[size_t(i)].place < hi) {
				const int32_t err = std::abs(all[size_t(i)].place - target_p);
				if (err < best_err) {
					best_err = err;
					best_dst = i;
				}
			}
		}
		if (best_dst >= 0 && src != best_dst) {
			votes[src - best_dst]++;
		}
	}
	if (votes.empty()) {
		return false;
	}
	int32_t best_k = 0, best_v = 0;
	for (const auto &kv : votes) {
		if (kv.second > best_v || (kv.second == best_v && std::abs(kv.first) < std::abs(best_k))) {
			best_k = kv.first;
			best_v = kv.second;
		}
	}
	if (best_k == 0 || (R.size() >= 2 && best_v < 2)) {
		return false;
	}
	// (BUS_NAMES_LEAVE: the whole run; a run cut at 64 pushed out names that belong right beside it, on the same lane)
	const int32_t run_max = (st.bus_fix & BUS_NAMES_LEAVE) ? INT32_MAX : 64;
	int32_t run_lo = min_idx, run_hi = max_idx;
	while (run_lo > 0 && all[size_t(run_lo)].place - all[size_t(run_lo - 1)].place <= GAP + 2 &&
			all[size_t(run_lo - 1)].uid != 0 && all[size_t(run_lo - 1)].kind == rk &&
			all[size_t(run_lo - 1)].stack == rs && (run_hi - run_lo + 1) < run_max) {
		run_lo--;
	}
	while (run_hi + 1 < int32_t(all.size()) && all[size_t(run_hi + 1)].place - all[size_t(run_hi)].place <= GAP + 2 &&
			all[size_t(run_hi + 1)].uid != 0 && all[size_t(run_hi + 1)].kind == rk &&
			all[size_t(run_hi + 1)].stack == rs && (run_hi - run_lo + 1) < run_max) {
		run_hi++;
	}
	for (int32_t i = min_idx; i <= max_idx; ++i) {
		if (all[size_t(i)].place >= lo && all[size_t(i)].place < hi) {
			continue;
		}
		const int32_t si = i + best_k;
		if (si < run_lo || si > run_hi) {
			return false;
		}
	}
	min_idx = run_lo;
	max_idx = run_hi;
	const int32_t perm_len = max_idx - min_idx + 1;
	for (const RItem &r : R) {
		if (!lmap.count(r.uid) && r.uid != 0) {
			int32_t at = find_near_j(eng, st, li, r.uid);
			if (at < 0) {
				const int32_t at2 = eng.find_uid(r.uid);
				if (at2 >= 0 && at2 != li) {
					at = at2;
				}
			}
			if (at >= 0) {
				eng.apply_now(ev_take(tick, r.uid, eng.pieces[eng.lines[size_t(at)].pieces.front()].key));
				events++;
			}
		}
	}
	line_all(eng, eng.lines[size_t(li)], all);
	if (int32_t(all.size()) <= max_idx) {
		return false;
	}
	// (a run longer than 64 isn't turned, turned whole the bus lost more: the names that left it go, the belt read is put right)
	const bool turn = !(st.bus_fix & BUS_NAMES_LEAVE) || perm_len <= 64;
	if (st.bus_fix & BUS_NAMES_LEAVE) {
		// the names that leave at one end get unknown ones where they stand; the turn then brings those to the other end
		const int32_t n_leave = std::min(std::abs(best_k), perm_len);
		for (int32_t q = 0; q < n_leave; ++q) {
			const uint64_t uid = all[size_t(best_k > 0 ? min_idx + q : max_idx - q)].uid;
			if (!provisional(uid) && !rset.count(uid) && JunctionCalls::relabel(eng, tick, piece_key, uid, temp_uid())) {
				events++;
			}
		}
		st.names_left++;
		line_all(eng, eng.lines[size_t(li)], all);
	}
	if (turn) {
		Event reb;
		reb.tick = tick;
		reb.kind = EV_REBUILD;
		reb.flags = EVF_WIRE;
		reb.piece = eng.pieces[size_t(eng.lines[size_t(li)].pieces.front())].key;
		reb.packed_permutation = true;
		reb.snap.reserve(all.size());
		for (int32_t i = 0; i < int32_t(all.size()); ++i) {
			const PItem &dst = all[size_t(i)];
			const int32_t dpi = eng.piece_at(eng.lines[size_t(li)], dst.place);
			if (dpi < 0) {
				return false;
			}
			const PItem &src = (i >= min_idx && i <= max_idx)
					? all[size_t(min_idx + (((i - min_idx + best_k) % perm_len + perm_len) % perm_len))]
					: dst;
			SnapItem sn;
			sn.piece = eng.pieces[size_t(dpi)].key;
			sn.pos = dst.place - eng.pieces[size_t(dpi)].off;
			sn.uid = src.uid;
			sn.kind = src.kind;
			sn.stack = src.stack;
			sn.spoil_tick = src.spoil_tick;
			sn.observed_gap = dst.observed_gap;
			if (!provisional(src.uid)) {
				sn.put_tick = src.put_tick;
				sn.from_line = src.from_line;
			}
			reb.snap.push_back(sn);
		}
		eng.apply_now(reb);
		events++;
	}
	line_all(eng, eng.lines[size_t(li)], all);
	lmap.clear();
	for (size_t i = 0; i < all.size(); ++i) {
		if (all[i].uid != 0) {
			lmap[all[i].uid] = int32_t(i);
		}
	}
	handle_same_line_case_b(eng, st, li, tick, lo, hi, R, rset, all, lmap, nullptr, nullptr, events, batch_read_keys);
	Event ps;
	ps.tick = tick;
	ps.kind = EV_PIECE_SET;
	ps.flags = EVF_WIRE;
	ps.piece = piece_key;
	fill_read_snaps(eng, pi, piece_key, R, E, all, lmap, lo, hi, ps.snap, st.hidden_gap);
	eng.apply_now(ps);
	events++;
	return true;
}

// A decision of the evidence pass, applied once the engine is back at the oldest tick (the engine's own replay then
// moves what the rules move and nothing else).
struct Dec {
	uint8_t kind = 0; // 0 fate, 1 hold, 2 end_hold, 3 EV_SIDE_BITS (mode=1 taught=1)
	int32_t side = 0;
	int32_t half = 0;
	int32_t dst_half = -1;
	FateReq fate;
	int64_t from = 0;
	int64_t until = 0;
	int64_t tick = 0;    // the observation's tick (rewrite log)
	int64_t key = 0;     // the lane the rewrite log names
	int32_t ob = -1;     // the observation (index in obs) the outcome counts for
	uint8_t outcome = OUT_FATE;
	bool back = false;   // a send-back's hold
	bool all = false;    // (end_hold, --belt-v2-hold-end=all) a read saw the input move: every open hold of the half ends
	bool cancel_finite = false; // (end_hold, BUS_ROW_FLOW) also shorten/cancel finite holds extending past `until`
	bool has_prev_oh = false; // (end_hold) open_holds entry erased during evidence(), restored if Engine stays held
	WireStats::OpenHold prev_oh;
	uint64_t uid = 0;
};

constexpr int64_t HOLD_OPEN = INT64_MAX;

// (--belt-v2-cross-kept) What a read of a splitter's input still shows on the input had not crossed by the read's tick; at
// place p it can't cross before p / speed more ticks. An item the engine has behind the splitter already gets a fate that
// says so: the replay goes back to its crossing, so the row behind it and the side's turn go back too. One that has left
// the output's line as well (another speed or another splitter right behind it) is held from its crossing instead: a fate
// doesn't look further than that line. A crossing that can't be taken back (its picture is out, the ring is too short, a
// piece was set since) stays; the input then waits until the item after it is due, and the read is not compared (the
// places differ by what is over, and the names of drawn items would be swapped).
struct KeptWord {
	int64_t tick = 0; // the read's
	int64_t not_before = 0;
};

void kept_on_input(Engine &eng, WireStats &st, const Ob &o, int32_t oi, const int64_t *flat, int32_t si, int32_t role,
		const WireJunction &J, std::vector<Dec> &decs, std::unordered_map<uint64_t, KeptWord> &kept) {
	const SideLines sl = side_lines(eng, J);
	const int32_t li = sl.in[role];
	if (li < 0 || o.n <= 0 || eng.lines[size_t(li)].end != END_SPLIT || size_t(si) >= eng.sides.size()) {
		return;
	}
	int64_t &newest = st.kept_tick[int64_t(si) * 2 + role];
	const bool older = o.tick < newest; // (than the last: its places are over, what it shows on the input still counts)
	newest = std::max(newest, o.tick);
	const int64_t speed = std::max<int64_t>(1, eng.lines[size_t(li)].speed);
	static thread_local std::vector<std::pair<int64_t, uint64_t>> rd; // [place, uid], front first
	rd.clear();
	for (int64_t q = 0; q < o.n; ++q) {
		rd.push_back({ flat[o.at + q * 4 + 2], uint64_t(flat[o.at + q * 4]) });
	}
	std::sort(rd.begin(), rd.end());
	const int64_t drawn = st.drawn_tick.v.load(std::memory_order_relaxed);
	int64_t set = -1;
	for (int32_t x : { sl.in[0], sl.in[1], sl.out[0], sl.out[1] }) {
		if (x >= 0) {
			set = std::max(set, eng.lines[size_t(x)].set_tick);
		}
	}
	struct Over {
		int64_t tick; // it crossed here
		uint64_t uid;
		int64_t bound; // the first tick it may cross is the one after
		bool far; // no longer on the output's line
	};
	static thread_local std::vector<Over> back;
	back.clear();
	const SplitPredState &P = eng.sides[size_t(si)].pred;
	size_t stays = 0;
	for (const auto &r : rd) {
		Loc w;
		if (r.second == 0 || provisional(r.second) || find_in_line(eng, li, r.second, w)) {
			continue;
		}
		Over v = { -1, r.second, o.tick + std::max<int64_t>(0, r.first) / speed, false };
		for (int c = 0; c < 2 && v.tick < 0; ++c) {
			if (sl.out[c] >= 0 && find_in_line(eng, sl.out[c], r.second, w) && w.from_line == li) {
				v.tick = w.put_tick;
			}
		}
		for (uint8_t i = 0; i < P.cross_hist_n && v.tick < 0; ++i) {
			const SplitCrossRec &c = P.cross_hist[(P.cross_hist_head + SplitPredState::CROSS_HIST_CAP - 1 - i) %
					SplitPredState::CROSS_HIST_CAP];
			if (c.uid == r.second && c.src_half == role && c.tick <= o.tick) {
				v.tick = c.tick;
				v.far = true;
			}
		}
		if (v.tick < 0 || v.tick > o.tick) {
			continue;
		}
		st.kept_seen++;
		if (v.tick <= drawn) {
			st.kept_drawn++;
			stays++;
		} else if (v.tick <= set || o.tick - v.tick >= int64_t(eng.held())) {
			st.kept_late++;
			stays++;
		} else {
			back.push_back(v);
		}
	}
	if (!back.empty() && stays == 0 && rd[0].second != back[0].uid && !provisional(rd[0].second)) {
		// (names swapped: the compare gives the first one back the name of the read's front, whose word this is)
		back.push_back({ o.tick, rd[0].second, o.tick + std::max<int64_t>(0, rd[0].first) / speed, false });
		st.kept_back--;
	}
	for (size_t i = 0; i < back.size(); ++i) {
		const int64_t bound = back[i].bound;
		Dec d;
		d.side = si;
		d.half = role;
		d.tick = o.tick;
		d.key = o.piece;
		d.ob = oi;
		d.outcome = OUT_BACK;
		d.uid = back[i].uid;
		if (back[i].far) {
			d.kind = 1;
			d.from = back[i].tick;
			d.until = std::max(bound, o.tick);
			st.kept_far++;
		} else {
			d.kind = 0;
			d.fate.uid = back[i].uid;
			d.fate.not_before = bound;
			d.fate.expire = bound + 2 * int64_t(eng.window());
			kept[back[i].uid] = { o.tick, bound };
		}
		decs.push_back(d);
		st.kept_back++;
	}
	if (stays > 0 || older) {
		st.kept_skip.push_back(oi);
	}
	if (stays > 0 && !older) {
		const int64_t slot = (GAP + speed - 1) / speed;
		const size_t i = std::min(stays, rd.size() - 1);
		const int64_t until = o.tick + std::max<int64_t>(0, rd[i].first) / speed + int64_t(stays - i) * slot;
		if (until > o.tick) {
			Dec d;
			d.kind = 1;
			d.side = si;
			d.half = role;
			d.from = o.tick + 1;
			d.until = until;
			d.tick = o.tick;
			d.key = o.piece;
			d.ob = oi;
			d.outcome = OUT_HOLD;
			decs.push_back(d);
			st.kept_waits++;
		}
	}
}

// (--belt-v2-cross-date) The items gone from a splitter's input between two reads, each with the latest tick both reads
// allow. The read's front stood a slot (64) behind the last one gone and has walked since that crossed, its first step on
// the crossing's own tick; the ones ahead of that crossed a slot's walk earlier each; none before it can have walked to
// the end from where the read before had it. Where the read's front was packed behind it and is still walking the tick is
// exact, else the crossing may have been earlier (the engine's own then stands). Not before the picture that is out, and
// an item a hint named keeps the hint's word. True: the read's crossings are all told.
bool date_gone(Engine &eng, WireStats &st, const Ob &o, int32_t oi, const int64_t *flat, int32_t si, int32_t role,
		const WireJunction &J, const std::unordered_set<uint64_t> &hinted, std::vector<Dec> &decs) {
	const SideLines sl = side_lines(eng, J);
	const int32_t li = sl.in[role];
	if (li < 0 || eng.lines[size_t(li)].end != END_SPLIT || size_t(si) >= eng.sides.size()) {
		return false;
	}
	std::vector<std::pair<int64_t, uint64_t>> rd; // [place, uid], front first
	for (int64_t q = 0; q < o.n; ++q) {
		rd.push_back({ flat[o.at + q * 4 + 2], uint64_t(flat[o.at + q * 4]) });
	}
	std::sort(rd.begin(), rd.end());
	WireStats::DateRead &pr = st.date_read[int64_t(si) * 2 + role];
	if (o.tick <= pr.tick) {
		return false;
	}
	WireStats::DateRead was;
	std::swap(was, pr);
	pr.tick = o.tick;
	pr.items = rd;
	const bool skipped = std::find(st.kept_skip.begin(), st.kept_skip.end(), oi) != st.kept_skip.end();
	if (skipped || was.tick < 0 || o.tick - was.tick >= int64_t(eng.held())) {
		return false;
	}
	const Line &L = eng.lines[size_t(li)];
	const int64_t speed = std::max<int64_t>(1, L.speed), slot = (GAP + speed - 1) / speed;
	auto in_read = [&](uint64_t u) {
		for (const auto &r : rd) {
			if (r.second == u) {
				return true;
			}
		}
		return false;
	};
	std::vector<std::pair<int64_t, uint64_t>> gone; // [place in the read before, -1 not in it; uid], in order
	for (const auto &p : was.items) {
		if (!in_read(p.second)) {
			gone.push_back(p);
		}
	}
	// what came and went between the two reads: ahead of the read's front on the engine's line
	Loc f;
	if (!rd.empty() && find_in_line(eng, li, rd[0].second, f)) {
		for (size_t i = size_t(L.head); i < size_t(L.head) + size_t(f.index) && i < L.items.size(); ++i) {
			const uint64_t u = L.items[i].uid;
			bool known = provisional(u) || in_read(u);
			for (const auto &g : gone) {
				known = known || g.second == u;
			}
			if (!known) {
				gone.push_back({ -1, u });
			}
		}
	}
	if (gone.empty()) {
		return false;
	}
	const int64_t drawn = std::min(st.drawn_tick.v.load(std::memory_order_relaxed), o.tick - 1);
	int64_t hi = o.tick;
	bool exact = false;
	if (!rd.empty()) {
		const int64_t walked = GAP - std::min<int64_t>(GAP, std::max<int64_t>(0, rd[0].first));
		hi = o.tick + 1 - (walked + speed - 1) / speed;
		for (const auto &p : was.items) {
			exact = exact || (p.second == rd[0].second && gone.back().first >= 0 && p.first - gone.back().first == GAP &&
					rd[0].first > 0);
		}
	}
	for (size_t i = gone.size(); i-- > 0;) {
		const uint64_t u = gone[i].second;
		const int64_t lo = std::min(o.tick, was.tick + (gone[i].first >= 0 ? gone[i].first / speed : 0) + 1);
		const int64_t at = std::min(o.tick, std::max({ hi, lo, drawn + 1 }));
		const bool sure = (exact && i + 1 == gone.size() && at == hi) || at == lo;
		hi = at - slot;
		bool told = provisional(u) || hinted.count(u) > 0;
		for (const Fate &x : eng.sides[size_t(si)].fates) {
			told = told || (x.uid == u && x.out >= 0);
		}
		Loc w;
		int64_t crossed = -1; // here
		bool out = false;
		for (int c = 0; c < 2 && !out; ++c) {
			if (sl.out[c] >= 0 && find_in_line(eng, sl.out[c], u, w) && w.from_line == li) {
				crossed = w.put_tick;
				out = true;
			}
		}
		if (told || (!out && !find_in_line(eng, li, u, w)) || (out && (crossed <= drawn || crossed == at)) ||
				(out && crossed < at && !sure && crossed >= lo)) {
			continue;
		}
		Dec d;
		d.kind = 0;
		d.side = si;
		d.half = role;
		d.fate.uid = u;
		d.fate.at = at;
		d.fate.not_before = std::max<int64_t>(0, (sure ? at : lo) - 1);
		d.fate.expire = o.tick + 2 * int64_t(eng.window());
		d.tick = o.tick;
		d.key = o.piece;
		d.ob = oi;
		d.outcome = OUT_FATE;
		d.uid = u;
		decs.push_back(d);
		st.dated++;
	}
	return true;
}

// (--belt-v2-cross-kept) One item's words put together: a fate replaces an earlier one of the same item, and neither word
// may be lost by that. A word of the read's tick or older that names the crossing itself (a hint) wins.
void merge_kept(Engine &eng, std::vector<Dec> &decs, const std::unordered_map<uint64_t, KeptWord> &kept, int64_t window) {
	static thread_local std::unordered_set<uint64_t> told;
	told.clear();
	for (const Dec &d : decs) {
		if (d.kind == 0 && d.fate.at >= 0) {
			told.insert(d.fate.uid);
		}
	}
	size_t n = 0;
	for (size_t i = 0; i < decs.size(); ++i) {
		Dec d = decs[i];
		if (d.kind == 0 && d.side >= 0 && size_t(d.side) < eng.sides.size()) {
			if (d.fate.at < 0 && d.fate.not_before > 0) {
				if (told.count(d.fate.uid)) {
					continue; // (the word with a date carries the bound, below)
				}
				const auto k = kept.find(d.fate.uid);
				if (k != kept.end()) {
					d.fate.not_before = std::max(d.fate.not_before, k->second.not_before);
				}
				for (const Fate &f : eng.sides[size_t(d.side)].fates) {
					if (f.uid == d.fate.uid && f.at > d.fate.not_before) {
						d.fate.at = f.at;
						d.fate.out = f.out;
						d.fate.expire = std::max(d.fate.expire, f.expire);
					}
				}
			} else if (d.fate.at >= 0 && d.fate.not_before == 0) {
				int64_t nb = 0;
				const auto k = kept.find(d.fate.uid);
				if (k != kept.end() && d.tick > k->second.tick) {
					nb = k->second.not_before;
				} else if (k == kept.end()) {
					for (const Fate &f : eng.sides[size_t(d.side)].fates) {
						if (f.uid == d.fate.uid) {
							nb = f.not_before;
						}
					}
				}
				if (nb > 0 && nb < d.tick) {
					d.fate.not_before = nb;
					d.fate.at = std::max(d.fate.at, nb + 1);
					d.fate.expire = std::max(d.fate.expire, d.fate.at + 2 * window);
				}
			}
		}
		decs[n++] = d;
	}
	decs.resize(n);
}

// The evidence of one update (obs sorted by tick, the engine at the oldest one; it ends further on and is taken back by
// the caller). Hints, rows, sh and the reads of junction pieces become fates and holds: nothing is written here.
void evidence(Engine &eng, WireStats &st, const std::vector<Ob> &obs, const int64_t *flat, std::vector<Dec> &decs,
		std::vector<uint8_t> &ob_out, std::unordered_map<uint64_t, KeptWord> &kept) {
	const int64_t window = int64_t(eng.window());
	// ids a hint of this update has on an output: an absent-output item of the same id is the fate's business
	static thread_local std::unordered_set<uint64_t> hinted;
	static thread_local std::unordered_set<int32_t> learned_sides;
	hinted.clear();
	learned_sides.clear();
	for (const Ob &o : obs) {
		if (o.type == OBS_HINT) {
			if (flat[o.at] > 0) {
				hinted.insert(uint64_t(flat[o.at]));
			}
			if (flat[o.at + 1] > 0) {
				hinted.insert(uint64_t(flat[o.at + 1]));
			}
		}
	}
	static thread_local std::vector<PItem> E;
	E.clear();
	for (size_t oi = 0; oi < obs.size(); ++oi) {
		const Ob &o = obs[oi];
		if (o.tick < eng.tick()) {
			continue; // (stale: the main loop says so)
		}
		if (o.type == OBS_HINT || o.type == OBS_ROW) {
			auto js = st.jside.find(o.piece);
			if (js == st.jside.end()) {
				continue;
			}
			const int32_t si = js->second;
			const WireJunction &J = st.junc[size_t(si)];
			eng.step_to(o.tick);
			const SideLines sl = side_lines(eng, J);
			if (o.type == OBS_HINT) {
				st.ev_hint++;
				for (int h = 0; h < 2; ++h) {
					// SEEN_OUT: the item the game has on output h
					const int64_t id = flat[o.at + h];
					if (id > 0 && sl.out[h] >= 0) {
						Loc where;
						bool found = false;
						const int32_t cand[2] = { sl.out[h], sl.out[1 - h] };
						for (int c = 0; c < 2 && !found; ++c) {
							found = find_in_line(eng, cand[c], uint64_t(id), where);
						}
						for (int x = 0; x < 2 && !found; ++x) {
							found = find_in_line(eng, sl.in[x], uint64_t(id), where);
						}
						if (!found) {
							continue;
						}
						if (where.line == sl.out[h]) {
							st.seen_out_ok++;
							if (eng.det_cfg.on() && si >= 0 && size_t(si) < eng.sides.size()) {
								SplitSide &S = eng.sides[size_t(si)];
								if (S.pred.topo_gen != eng.topo_gen()) {
									eng.invalidate_side_confidence(S, o.tick, VREASON_TOPOLOGY_CHANGE, false);
								} else if (where.from_line == sl.in[0] || where.from_line == sl.in[1]) {
									const int src_h = (where.from_line == sl.in[0]) ? 0 : 1;
									bool contra = false;
									const bool credited = eng.eliminate_incompatible_states(
											S, uint64_t(id), where.put_tick, src_h, h, o.tick, contra);
									if (credited && !contra) {
										eng.promote_confidence(S, o.tick);
									}
								}
							}
						} else if (st.evidence_mask & 1) {
							bool corrected = false;
							if (eng.det_cfg.on() && si >= 0 && size_t(si) < eng.sides.size()) {
								SplitSide &S = eng.sides[size_t(si)];
								if (S.pred.topo_gen != eng.topo_gen()) {
									eng.invalidate_side_confidence(S, o.tick, VREASON_TOPOLOGY_CHANGE, false);
								}
								int src_h = -1;
								if (where.line == sl.in[0]) {
									src_h = 0;
								} else if (where.line == sl.in[1]) {
									src_h = 1;
								} else if (where.from_line == sl.in[0]) {
									src_h = 0;
								} else if (where.from_line == sl.in[1]) {
									src_h = 1;
								}
								if (src_h >= 0) {
									bool contra = false;
									eng.eliminate_incompatible_states(S, uint64_t(id), where.put_tick, src_h, h, o.tick, contra);
									if ((contra || where.line == sl.out[1 - h]) && eng.det_cfg.local_on()) {
										corrected = eng.localized_split_correction(si, src_h, h, uint64_t(id), o.tick);
									}
								}
							}
							if (corrected) {
								ob_out[oi] = OUT_FATE;
								st.seen_out_fixed++;
							} else {
								Dec d;
								d.kind = 0;
								d.side = si;
								d.half = h;
								d.dst_half = h;
								d.fate.uid = uint64_t(id);
								d.fate.out = int8_t(h);
								d.fate.at = where.line == sl.out[1 - h] && where.put_tick >= 0 ? where.put_tick : o.tick;
								d.fate.expire = d.fate.at + 2 * window;
								d.tick = o.tick;
								d.key = J.out_key[h];
								d.ob = int32_t(oi);
								d.outcome = OUT_FATE;
								d.uid = uint64_t(id);
								decs.push_back(d);
								ob_out[oi] = OUT_FATE;
								st.seen_out_fixed++;
							}
						}
					}
					// AT_FRONT: the item the game has at the front of input h, not crossed
					const int64_t fid = flat[o.at + 2 + h];
					if (fid > 0 && sl.in[h] >= 0) {
						Loc where;
						const int32_t cand[3] = { sl.in[h], sl.out[0], sl.out[1] };
						bool found = false;
						for (int c = 0; c < 3 && !found; ++c) {
							found = find_in_line(eng, cand[c], uint64_t(fid), where);
						}
						if (!found) {
							continue;
						}
						if (where.line == sl.in[h]) {
							if (where.index == 0) {
								st.front_ok++;
							} else if (st.evidence_mask & 2) {
								// the items ahead of it crossed by now: each a fate for any output
								const Line &L = eng.lines[size_t(sl.in[h])];
								int32_t n = 0;
								for (size_t b = 0; b < L.blocks.size() && n < where.index; ++b) {
									for (int32_t k = 0; k < L.blocks[b].count && n < where.index; ++k, ++n) {
										Dec d;
										d.kind = 0;
										d.side = si;
										d.half = h;
										d.fate.uid = L.items[size_t(L.blocks[b].start + k)].uid;
										d.fate.out = (n == 0 && (st.evidence_mask & 1)) ? paired_output(eng, sl, flat, obs, oi, h) : -1;
										d.fate.at = o.tick;
										d.fate.expire = o.tick + 2 * window;
										d.tick = o.tick;
										d.key = J.in_key[h];
										d.ob = int32_t(oi);
										d.outcome = OUT_FATE;
										d.uid = d.fate.uid;
										decs.push_back(d);
									}
								}
								ob_out[oi] = OUT_FATE;
								st.front_ahead++;
							}
						} else if ((st.evidence_mask & 4) && (where.line == sl.out[0] || where.line == sl.out[1]) &&
								where.put_tick >= 0 && where.put_tick <= o.tick) {
							// the engine crossed it, the game has it at the front: held from its put to now
							const int32_t dh = (where.line == sl.out[0]) ? 0 : 1;
							if (eng.det_cfg.local_on() && eng.localized_split_correction(si, h, -1, uint64_t(fid), o.tick)) {
								ob_out[oi] = OUT_BACK;
								st.front_back++;
							} else {
								Dec d;
								d.kind = 1;
								d.side = si;
								d.half = h;
								d.dst_half = dh;
								d.from = where.put_tick;
								d.until = o.tick;
								d.tick = o.tick;
								d.key = J.in_key[h];
								d.ob = int32_t(oi);
								d.outcome = OUT_BACK;
								d.back = true;
								d.uid = uint64_t(fid);
								decs.push_back(d);
								ob_out[oi] = OUT_BACK;
								st.front_back++;
							}
						}
					}
				}
			} else {
				// STANDS: a row [since, f0, f1]
				st.ev_row++;
				int64_t since = flat[o.at];
				if (st.row_since_max > 0 && since < o.tick - st.row_since_max) {
					since = o.tick - st.row_since_max;
					st.row_since_cut++;
				}
				const bool row_holds = (st.bus_fix & BUS_ROW_HOLDS) != 0;
				const bool row_flow_free = row_holds && ((st.bus_fix & BUS_ROW_FLOW_FREE) != 0);
				const bool row_flow_stand = row_holds && !row_flow_free && ((st.bus_fix & BUS_ROW_FLOW_STAND) != 0);
				const bool row_flow_adaptive = row_holds && !row_flow_free && !row_flow_stand && ((st.bus_fix & BUS_ROW_FLOW_ADAPTIVE) != 0);
				const bool row_flow_on = row_holds && !row_flow_free && !row_flow_stand && !row_flow_adaptive && ((st.bus_fix & BUS_ROW_FLOW) != 0);
				const bool row_flow = row_flow_on || row_flow_stand || row_flow_free || row_flow_adaptive;
				for (int h = 0; h < 2; ++h) {
					const int64_t f = flat[o.at + 1 + h];
					const int64_t hk = int64_t(si) * 2 + h;
					WireStats::RowFlow *rf = (row_flow || eng.det_cfg.on()) ? &st.row_flow[hk] : nullptr;
					const uint64_t prev_front = rf ? rf->last_front : 0;
					const int64_t last_change = rf ? rf->last_change_tick : INT64_MIN;
					bool suppress_open_hold = false;
					if (eng.det_cfg.on() && si >= 0 && size_t(si) < eng.sides.size()) {
						const SplitSide &S = eng.sides[size_t(si)];
						const bool half_blocked = (S.pred.half_blocked_mask & uint8_t(1u << h)) != 0;
						const bool steady_flow = !half_blocked &&
								(S.pred.pred_mode == PMODE_PACKED_FLOW || S.pred.pred_mode == PMODE_TRICKLE) &&
								S.pred.confidence >= CONF_STABLE && S.pred.topo_gen == eng.topo_gen();
						suppress_open_hold = steady_flow;
					}
					auto oh = st.open_holds.find(hk);
					int64_t d_end = INT64_MIN;
					if (oh != st.open_holds.end()) {
						if (f != 0 && uint64_t(f) == oh->second.front) {
							oh->second.seen = o.tick;
							if (rf) {
								rf->last_front = uint64_t(f);
								rf->last_seen_tick = o.tick;
							}
							continue;
						}
						if (!row_holds && f != 0 && Engine::hold_keep_any) {
							// (--belt-v2-hold-keep-any) the side still stands with another front: the hold goes on (no free
							// ticks between an end and a new hold for the engine to cross a burst in)
							if ((st.bus_fix & BUS_ROW_FATES) && J.in_key[h] >= 0) {
								// (bus round 20) the front changed while the side stands: the items the engine has ahead of the
								// new front crossed since the last row (an output-limited side trickling), each a GONE fate by
								// the row's tick, so the held engine crosses them then instead of at the next read
								const int32_t ip = eng.piece_index(J.in_key[h]);
								const int32_t il = ip >= 0 ? eng.pieces[size_t(ip)].line : -1;
								if (il >= 0) {
									const Line &IL = eng.lines[size_t(il)];
									size_t k = 0;
									for (size_t i = size_t(IL.head); i < IL.items.size() && i < size_t(IL.head) + 17; ++i) {
										if (IL.items[i].uid == uint64_t(f)) {
											k = i;
											break;
										}
									}
									for (size_t i = size_t(IL.head); i < k; ++i) {
										const uint64_t u = IL.items[i].uid;
										if (provisional(u)) {
											break;
										}
										Dec d;
										d.kind = 0;
										d.side = si;
										d.half = h;
										d.fate.uid = u;
										d.fate.out = -1;
										d.fate.at = (st.bus_fix & BUS_ROW_FATES_SINCE) ? std::max(since + 1, o.tick - window + 2) : o.tick;
										d.fate.expire = o.tick + 2 * window;
										d.tick = o.tick;
										d.key = J.in_key[h];
										d.ob = int32_t(oi);
										d.outcome = OUT_FATE;
										d.uid = u;
										decs.push_back(d);
										st.row_fates++;
									}
								}
							}
							oh->second.front = uint64_t(f);
							oh->second.seen = o.tick;
							st.hold_kept_rows++;
							continue;
						}
						Dec d;
						d.kind = 2;
						d.side = si;
						d.half = h;
						d.until = std::min(since, o.tick);
						if (st.row_mid > 0 && row_holds && since < o.tick && o.tick - since <= 12) {
							// (a longer span: a stall, rewind or resync; keep the old end)
							d.until = since + (o.tick - since) * int64_t(std::min(st.row_mid, 100)) / 100;
						}
						d_end = d.until;
						d.all = row_holds;
						d.cancel_finite = row_flow;
						st.hold_end_row++;
						st.row_span[std::max<int64_t>(0, std::min<int64_t>(15, o.tick - since))]++;
						d.tick = o.tick;
						d.key = J.in_key[h];
						d.ob = int32_t(oi);
						d.outcome = OUT_HOLD;
						d.has_prev_oh = true;
						d.prev_oh = oh->second;
						decs.push_back(d);
						st.open_holds.erase(oh);
						ob_out[oi] = OUT_HOLD;
					} else if (row_flow && prev_front != 0 && prev_front != uint64_t(f) &&
							si >= 0 && size_t(si) < eng.sides.size()) {
						int64_t end_u = std::min(since, o.tick);
						if (st.row_mid > 0 && row_holds && since < o.tick && o.tick - since <= 12) {
							end_u = since + (o.tick - since) * int64_t(std::min(st.row_mid, 100)) / 100;
						}
						bool has_fin = false;
						for (const Hold &hh : eng.sides[size_t(si)].holds[h]) {
							if (hh.until > end_u) {
								has_fin = true;
								break;
							}
						}
						if (has_fin) {
							d_end = end_u;
							Dec d;
							d.kind = 2;
							d.side = si;
							d.half = h;
							d.until = end_u;
							d.all = true;
							d.cancel_finite = true;
							st.hold_cancel_finite++;
							d.tick = o.tick;
							d.key = J.in_key[h];
							d.ob = int32_t(oi);
							d.outcome = OUT_HOLD;
							decs.push_back(d);
							ob_out[oi] = OUT_HOLD;
						}
					}
					if (f != 0) {
						int64_t h_from = o.tick;
						if ((row_holds || Engine::hold_since) && since < o.tick && window >= 2) {
							// (--belt-v2-hold-since / --belt-v2-row-holds) held from the tick the row says the front stood, within the window
							h_from = std::max(since, o.tick - window + 2);
						}
						if (d_end != INT64_MIN) {
							h_from = std::max(h_from, std::min(o.tick, d_end + 1));
						}
						const bool changed = row_flow && prev_front != 0 && prev_front != uint64_t(f);
						auto emit_open_hold = [&](int64_t from_tick) {
							if (suppress_open_hold) {
								if (rf) {
									if (changed) {
										rf->last_change_tick = o.tick;
									}
									rf->last_front = uint64_t(f);
									rf->last_seen_tick = o.tick;
									rf->consec = 0;
								}
								return;
							}
							Dec d;
							d.kind = 1;
							d.side = si;
							d.half = h;
							d.from = from_tick;
							d.until = HOLD_OPEN;
							d.tick = o.tick;
							d.key = J.in_key[h];
							d.ob = int32_t(oi);
							d.outcome = OUT_HOLD;
							d.uid = uint64_t(f);
							decs.push_back(d);
							WireStats::OpenHold nh;
							nh.front = uint64_t(f);
							nh.from = o.tick;
							nh.seen = o.tick;
							st.open_holds[hk] = nh;
							ob_out[oi] = OUT_HOLD;
							rf->last_front = uint64_t(f);
							rf->last_seen_tick = o.tick;
							rf->consec = 0;
						};
						auto emit_finite_hold = [&](int64_t from_tick, int64_t until_tick) {
							Dec d;
							d.kind = 1;
							d.side = si;
							d.half = h;
							d.from = std::min(from_tick, until_tick);
							d.until = until_tick;
							d.tick = o.tick;
							d.key = J.in_key[h];
							d.ob = int32_t(oi);
							d.outcome = OUT_HOLD;
							d.uid = uint64_t(f);
							decs.push_back(d);
							st.row_flow_finite++;
							ob_out[oi] = OUT_HOLD;
							rf->last_front = uint64_t(f);
							if (st.row_flow_bp) {
								rf->last_seen_tick = o.tick;
							}
						};
						if (row_flow_free) {
							// (--belt-v2-row-flow=free) OBS_ROW never opens any hold; rely on SplitSide::cross() + OBS_HELD + ABSENT_OUT
							if (changed) {
								rf->last_change_tick = o.tick;
							}
							rf->last_front = uint64_t(f);
							rf->consec = 0;
						} else if (row_flow_adaptive) {
							const bool backed = (si >= 0 && size_t(si) < eng.sides.size()) &&
									side_output_backed(eng, eng.sides[size_t(si)], h, o.tick);
							const bool confirmed_stand = !changed &&
									((o.tick - since >= 24) ||
									 (prev_front == uint64_t(f) && last_change != INT64_MIN && (o.tick - last_change >= 24)));
							if (confirmed_stand) {
								if (prev_front == 0 || last_change == INT64_MIN) {
									rf->last_change_tick = std::min(since, o.tick);
								}
								emit_open_hold(h_from);
							} else {
								if (changed) {
									rf->last_change_tick = o.tick;
								} else if (prev_front == 0 || last_change == INT64_MIN) {
									rf->last_change_tick = std::min(since, o.tick);
								}
								// Bound unheld window after row_mid/close and bridge sample gap when backed or unchanged.
								emit_finite_hold(h_from, (backed || !changed) ? (o.tick + 6) : o.tick);
							}
						} else if (row_flow_stand) {
							const bool backed = (si >= 0 && size_t(si) < eng.sides.size()) &&
									side_output_backed(eng, eng.sides[size_t(si)], h, o.tick);
							const bool stand_open = !changed && ((prev_front == uint64_t(f)) || (o.tick - since >= 12));
							if (stand_open) {
								emit_open_hold(h_from);
							} else {
								if (changed) {
									rf->last_change_tick = o.tick;
								}
								emit_finite_hold(h_from, (backed || !changed) ? (o.tick + 6) : o.tick);
							}
						} else {
							const bool fast_dt = (last_change != INT64_MIN && o.tick - last_change <= 8);
							if (rf) {
								if (changed) {
									rf->consec = fast_dt ? (rf->consec + 1) : 1;
								} else if (prev_front == uint64_t(f)) {
									rf->consec = 0;
								}
							}
							const bool target_free = st.row_flow_bp && row_flow_on && si >= 0 && size_t(si) < eng.sides.size() &&
									side_target_free_flowing(eng, eng.sides[size_t(si)], h, uint64_t(f), o.tick);
							if (row_flow_on && changed && fast_dt && rf->consec >= 3 && (o.tick - since <= 8)) {
								// (--belt-v2-row-flow=on, Wave 1) continuously flowing splitter input (3+ consecutive 6-tick front
								// changes): emit finite [h_from, o.tick] + deferred HOLD_OPEN at o.tick + 7 (skipped when
								// --belt-v2-row-flow-bp=on verifies target output is free-flowing).
								if (h_from <= o.tick) {
									Dec d;
									d.kind = 1;
									d.side = si;
									d.half = h;
									d.from = h_from;
									d.until = o.tick;
									d.tick = o.tick;
									d.key = J.in_key[h];
									d.ob = int32_t(oi);
									d.outcome = OUT_HOLD;
									d.uid = uint64_t(f);
									decs.push_back(d);
									st.row_flow_finite++;
								}
								if (target_free) {
									ob_out[oi] = OUT_HOLD;
									rf->last_front = uint64_t(f);
									rf->last_change_tick = o.tick;
									rf->last_seen_tick = o.tick;
								} else {
									Dec d2;
									d2.kind = 1;
									d2.side = si;
									d2.half = h;
									d2.from = o.tick + 7;
									d2.until = HOLD_OPEN;
									d2.tick = o.tick;
									d2.key = J.in_key[h];
									d2.ob = int32_t(oi);
									d2.outcome = OUT_HOLD;
									d2.uid = uint64_t(f);
									decs.push_back(d2);
									WireStats::OpenHold nh;
									nh.front = uint64_t(f);
									nh.from = o.tick + 7;
									nh.seen = o.tick;
									st.open_holds[hk] = nh;
									ob_out[oi] = OUT_HOLD;
									rf->last_front = uint64_t(f);
									rf->last_change_tick = o.tick;
									if (st.row_flow_bp) {
										rf->last_seen_tick = o.tick;
									}
								}
							} else if (suppress_open_hold) {
								if (rf) {
									if (changed) {
										rf->last_change_tick = o.tick;
									}
									rf->last_front = uint64_t(f);
									rf->last_seen_tick = o.tick;
									rf->consec = 0;
								}
							} else {
								Dec d;
								d.kind = 1;
								d.side = si;
								d.half = h;
								d.from = h_from;
								d.until = HOLD_OPEN;
								d.tick = o.tick;
								d.key = J.in_key[h];
								d.ob = int32_t(oi);
								d.outcome = OUT_HOLD;
								d.uid = uint64_t(f);
								decs.push_back(d);
								WireStats::OpenHold nh;
								nh.front = uint64_t(f);
								nh.from = o.tick;
								nh.seen = o.tick;
								st.open_holds[hk] = nh;
								ob_out[oi] = OUT_HOLD;
								if (rf) {
									if (changed) {
										rf->last_change_tick = o.tick;
									}
									rf->last_front = uint64_t(f);
									rf->last_seen_tick = o.tick;
								}
							}
						}
					} else if (rf) {
						if (rf->last_front != 0) {
							rf->last_change_tick = o.tick;
						}
						rf->last_front = 0;
						rf->last_seen_tick = o.tick;
						rf->consec = 0;
					}
				}
			}
			continue;
		}
		if (o.type == OBS_HELD) {
			if (Engine::strict_owner) {
				auto read = st.last_in_read.find(o.piece);
				if (read != st.last_in_read.end() && read->second.stale_at(o.tick)) {
					continue; // Don't reopen an anonymous hold over newer named evidence.
				}
			}
			auto jr = st.jrole.find(o.piece);
			if (jr == st.jrole.end() || jr->second.second > 1) {
				continue;
			}
			eng.step_to(o.tick);
			st.ev_held++;
			const int32_t si = jr->second.first, h = jr->second.second;
			const int64_t hk = int64_t(si) * 2 + h;
			if (st.open_holds.count(hk)) {
				st.open_holds[hk].seen = o.tick;
				continue;
			}
			Dec d;
			d.kind = 1;
			d.side = si;
			d.half = h;
			d.from = o.tick;
			d.until = HOLD_OPEN;
			d.tick = o.tick;
			d.key = o.piece;
			d.ob = int32_t(oi);
			d.outcome = OUT_HOLD;
			decs.push_back(d);
			WireStats::OpenHold nh;
			nh.from = o.tick;
			nh.seen = o.tick;
			st.open_holds[hk] = nh;
			ob_out[oi] = OUT_HOLD;
			continue;
		}
		if (o.type != OBS_READ) {
			continue;
		}
		auto jr = st.jrole.find(o.piece);
		if (jr == st.jrole.end()) {
			continue;
		}
		const int32_t si = jr->second.first, role = jr->second.second;
		const WireJunction &J = st.junc[size_t(si)];
		const int32_t pi = eng.piece_index(o.piece);
		if (pi < 0 || eng.pieces[size_t(pi)].line < 0) {
			continue;
		}
		eng.step_to(o.tick);
		if (role <= 1) {
			// an input: GONE_IN (its front item is not in the read: it crossed by this tick), else the read ends a hold
			const int64_t hk = int64_t(si) * 2 + role;
			bool gone = false;
			const Line &L = eng.lines[size_t(eng.pieces[size_t(pi)].line)];
			if (st.cross_kept) {
				kept_on_input(eng, st, o, int32_t(oi), flat, si, role, J, decs, kept);
			}
			if (!L.blocks.empty() && L.pieces.front() == pi && L.count() > 0) {
				const Item &fr = L.items[size_t(L.head)];
				const int32_t fplace = L.blocks[0].place;
				if (fplace < eng.pieces[size_t(pi)].length) {
					gone = true;
					for (int64_t q = 0; q < o.n; ++q) {
						if (uint64_t(flat[o.at + q * 4]) == fr.uid) {
							gone = false;
							break;
						}
					}
					if (gone && o.n > 0 && provisional(fr.uid)) {
						gone = false; // (ours for the loader fill's put: the read names the game's)
					}
					if (gone && o.n > 0 && st.cross_kept) {
						// not in the read because the engine is ahead (the read's items crossed here already), not because
						// it crossed in the game: that shows only with an item of the read behind it
						bool behind = false;
						for (int64_t q = 0; q < o.n && !behind; ++q) {
							Loc w;
							behind = find_in_line(eng, eng.pieces[size_t(pi)].line, uint64_t(flat[o.at + q * 4]), w);
						}
						if (!behind) {
							gone = false;
							st.kept_not_gone++;
						}
					}
					if (gone && !(st.cross_date && date_gone(eng, st, o, int32_t(oi), flat, si, role, J, hinted, decs))) {
						Dec d;
						d.kind = 0;
						d.side = si;
						d.half = role;
						d.fate.uid = fr.uid;
						d.fate.out = -1;
						d.fate.at = o.tick;
						d.fate.expire = o.tick + 2 * window;
						if (Engine::gone_backdate && o.n > 0 && L.speed > 0 && L.count() > 1) {
							// (--belt-v2-gone-backdate) the read's front is the item behind ours, walked up from a slot back:
							// it crossed (64 - its place) / speed ticks before the read (its place 0: at least a slot's walk)
							int64_t rp = INT64_MAX;
							uint64_t ru = 0;
							for (int64_t q = 0; q < o.n; ++q) {
								if (flat[o.at + q * 4 + 2] < rp) {
									rp = flat[o.at + q * 4 + 2];
									ru = uint64_t(flat[o.at + q * 4]);
								}
							}
							if (ru == L.items[size_t(L.head) + 1].uid && rp >= 0 && rp < GAP) {
								const int64_t back = (GAP - rp + L.speed - 1) / L.speed;
								d.fate.at = std::max<int64_t>(o.tick - back, o.tick - window + 2);
								st.gone_backdated++;
							}
						}
						d.tick = o.tick;
						d.key = o.piece;
						d.ob = int32_t(oi);
						d.outcome = OUT_FATE;
						d.uid = fr.uid;
						decs.push_back(d);
						ob_out[oi] = OUT_FATE;
						st.ev_gone_in++;
						if (Engine::gone_all && o.n > 0) {
							// (--belt-v2-gone-all) every item the engine has ahead of the read's front crossed by this tick
							// too (a side trickling out as its output frees room crosses several between two reads)
							int64_t rp = INT64_MAX;
							uint64_t ru = 0;
							for (int64_t q = 0; q < o.n; ++q) {
								if (flat[o.at + q * 4 + 2] < rp) {
									rp = flat[o.at + q * 4 + 2];
									ru = uint64_t(flat[o.at + q * 4]);
								}
							}
							size_t k = 0; // (not found: nothing more)
							for (size_t i = size_t(L.head) + 1; i < L.items.size() && i < size_t(L.head) + 17; ++i) {
								if (L.items[i].uid == ru) {
									k = i;
									break;
								}
							}
							for (size_t i = size_t(L.head) + 1; i < k; ++i) {
								const uint64_t u = L.items[i].uid;
								if (provisional(u)) {
									break;
								}
								Dec d2 = d;
								d2.fate.uid = u;
								d2.uid = u;
								decs.push_back(d2);
								st.gone_more++;
							}
						}
					}
				}
			}
			if (st.cross_date && !gone) {
				date_gone(eng, st, o, int32_t(oi), flat, si, role, J, hinted, decs); // (over here already, on another tick)
			}
			auto oh = st.open_holds.find(hk);
			const bool row_flow_on = ((st.bus_fix & BUS_ROW_HOLDS) != 0) &&
					((st.bus_fix & (BUS_ROW_FLOW | BUS_ROW_FLOW_FREE | BUS_ROW_FLOW_STAND | BUS_ROW_FLOW_ADAPTIVE)) != 0);
			if (oh != st.open_holds.end() && (st.bus_fix & BUS_ROW_HOLDS)) {
				int64_t fpos = INT64_MAX;
				uint64_t fuid = 0;
				for (int64_t q = 0; q < o.n; ++q) {
					const int64_t pos = flat[o.at + q * 4 + 2];
					if (pos < fpos) {
						fpos = pos;
						fuid = uint64_t(flat[o.at + q * 4]);
					}
				}
				if (row_flow_on) {
					// (BUS_ROW_FLOW) keep front-named hold if front item still matches at end (fpos <= 2); keep unnamed hold only if !gone && fpos <= 2
					WireStats::RowFlow *rf_ptr = eng.det_cfg.on() ? &st.row_flow[hk] : nullptr;
					const bool stationary_det = rf_ptr && o.n > 0 && oh->second.front != 0 &&
							fuid == oh->second.front && fpos <= L.speed &&
							rf_ptr->last_fpos >= 0 && fpos == rf_ptr->last_fpos;
					if (rf_ptr) {
						rf_ptr->last_fpos = (o.n > 0) ? int32_t(fpos) : -1;
						rf_ptr->last_seen_tick = o.tick;
					}
					if (o.n > 0 && oh->second.front != 0 && fuid == oh->second.front && (fpos <= 2 || stationary_det)) {
						oh->second.seen = o.tick;
						st.hold_kept_reads++;
						continue;
					}
					if (o.n > 0 && oh->second.front == 0 && !gone && fpos <= 2) {
						oh->second.seen = o.tick;
						st.hold_kept_reads++;
						continue;
					}
				} else {
					if (eng.det_cfg.on()) {
						WireStats::RowFlow &rf = st.row_flow[hk];
						rf.last_fpos = (o.n > 0) ? int32_t(fpos) : -1;
						rf.last_seen_tick = o.tick;
					}
					const int64_t keep_at = Engine::hold_keep_ticks > 0 ? std::max<int64_t>(0, 64 - int64_t(Engine::hold_keep_ticks) * L.speed)
							: int64_t(Engine::hold_keep_pos);
					if (o.n > 0 && oh->second.front != 0 && fuid == oh->second.front) {
						oh->second.seen = o.tick;
						st.hold_kept_reads++;
						continue;
					}
					if (o.n > 0 && oh->second.front == 0 && !gone && fpos <= keep_at) {
						oh->second.seen = o.tick;
						st.hold_kept_reads++;
						continue;
					}
				}
				if (o.n > 0) {
					(fpos > 2 ? st.hold_end_moved : st.hold_end_other)++;
				}
				Dec d;
				d.kind = 2;
				d.side = si;
				d.half = role;
				d.until = gone ? o.tick - 1 : o.tick;
				d.all = true;
				d.cancel_finite = row_flow_on;
				d.tick = o.tick;
				d.key = o.piece;
				d.ob = int32_t(oi);
				d.outcome = OUT_HOLD;
				d.has_prev_oh = true;
				d.prev_oh = oh->second;
				decs.push_back(d);
				st.open_holds.erase(oh);
				if (row_flow_on) {
					WireStats::RowFlow &rf = st.row_flow[hk];
					rf.last_change_tick = o.tick;
					rf.last_front = (o.n > 0) ? fuid : 0;
					rf.consec = 0;
				}
				if (ob_out[oi] == OUT_SAME) {
					ob_out[oi] = OUT_HOLD;
				} else if (Engine::sink_ext_hold && eng.pieces[size_t(pi)].unread_ext && o.n >= 2) {
					int64_t p0 = INT64_MAX, p1 = INT64_MAX;
					uint64_t fuid = 0;
					for (int64_t q = 0; q < o.n; ++q) {
						const int64_t pos = flat[o.at + q * 4 + 2];
						if (pos < p0) {
							p1 = p0;
							p0 = pos;
							fuid = uint64_t(flat[o.at + q * 4]);
						} else if (pos < p1) {
							p1 = pos;
						}
					}
					if (p0 == 0 && p1 <= GAP) {
						Dec d;
						d.kind = 1;
						d.side = si;
						d.half = role;
						d.from = o.tick;
						d.until = o.tick + 4;
						d.tick = o.tick;
						d.key = o.piece;
						d.ob = int32_t(oi);
						d.outcome = OUT_HOLD;
						d.uid = fuid;
						decs.push_back(d);
						st.row_flow_finite++;
						WireStats::RowFlow &rf = st.row_flow[hk];
						rf.last_front = fuid;
						rf.last_change_tick = o.tick;
						rf.consec = 0;
						if (ob_out[oi] == OUT_SAME) {
							ob_out[oi] = OUT_HOLD;
						}
					}
				}
				continue;
			}
			if (oh == st.open_holds.end() && row_flow_on && si >= 0 && size_t(si) < eng.sides.size()) {
				if (gone) {
					auto rfit = st.row_flow.find(hk);
					if (rfit != st.row_flow.end()) {
						rfit->second.last_change_tick = o.tick;
						rfit->second.consec = 0;
					}
					const int64_t end_u = o.tick - 1;
					bool has_fin = false;
					for (const Hold &hh : eng.sides[size_t(si)].holds[role]) {
						if (hh.until > end_u) {
							has_fin = true;
							break;
						}
					}
					if (has_fin) {
						Dec d;
						d.kind = 2;
						d.side = si;
						d.half = role;
						d.until = end_u;
						d.all = true;
						d.cancel_finite = true;
						st.hold_cancel_finite++;
						d.tick = o.tick;
						d.key = o.piece;
						d.ob = int32_t(oi);
						d.outcome = OUT_HOLD;
						decs.push_back(d);
						if (ob_out[oi] == OUT_SAME) {
							ob_out[oi] = OUT_HOLD;
						}
					}
				} else if (Engine::sink_ext_hold && eng.pieces[size_t(pi)].unread_ext && o.n >= 2) {
					int64_t p0 = INT64_MAX, p1 = INT64_MAX;
					uint64_t fuid = 0;
					for (int64_t q = 0; q < o.n; ++q) {
						const int64_t pos = flat[o.at + q * 4 + 2];
						if (pos < p0) {
							p1 = p0;
							p0 = pos;
							fuid = uint64_t(flat[o.at + q * 4]);
						} else if (pos < p1) {
							p1 = pos;
						}
					}
					if (p0 == 0 && p1 <= GAP) {
						Dec d;
						d.kind = 1;
						d.side = si;
						d.half = role;
						d.from = o.tick;
						d.until = o.tick + 4;
						d.tick = o.tick;
						d.key = o.piece;
						d.ob = int32_t(oi);
						d.outcome = OUT_HOLD;
						d.uid = fuid;
						decs.push_back(d);
						st.row_flow_finite++;
						WireStats::RowFlow &rf = st.row_flow[hk];
						rf.last_front = fuid;
						rf.last_change_tick = o.tick;
						rf.consec = 0;
						if (ob_out[oi] == OUT_SAME) {
							ob_out[oi] = OUT_HOLD;
						}
					}
				}
				continue;
			}
			if (oh != st.open_holds.end() && (!gone || Engine::hold_keep_any) && Engine::hold_end_all && o.n > 0) {
				// (--belt-v2-hold-end=all) a read showing the input still standing (its front at the very end, the item the
				// hold named if it named one) keeps the hold: only one where the game's front moved or crossed ends it
				int64_t fpos = INT64_MAX;
				uint64_t fuid = 0;
				for (int64_t q = 0; q < o.n; ++q) {
					const int64_t pos = flat[o.at + q * 4 + 2];
					if (pos < fpos) {
						fpos = pos;
						fuid = uint64_t(flat[o.at + q * 4]);
					}
				}
				// (--belt-v2-hold-keep-ticks=N) by time: the read's front still walking up from a slot back, under N ticks
				// of its line's speed after the crossing, ends it; standing or walked longer, the side still trickles
				const int64_t keep_at = Engine::hold_keep_ticks > 0 ? std::max<int64_t>(0, 64 - int64_t(Engine::hold_keep_ticks) * L.speed)
						: int64_t(Engine::hold_keep_pos);
				if (fpos <= keep_at && (Engine::hold_keep_any || oh->second.front == 0 || oh->second.front == fuid)) {
					oh->second.seen = o.tick;
					if (Engine::hold_keep_any) {
						oh->second.front = fuid; // (the game's front now: one crossed, the next stands)
					}
					st.hold_kept_reads++;
					continue;
				}
				(fpos > 2 ? st.hold_end_moved : st.hold_end_other)++;
			}
			if (oh != st.open_holds.end()) {
				Dec d;
				d.kind = 2;
				d.side = si;
				d.half = role;
				d.until = gone ? o.tick - 1 : o.tick;
				d.all = Engine::hold_end_all;
				d.tick = o.tick;
				d.key = o.piece;
				d.ob = int32_t(oi);
				d.outcome = OUT_HOLD;
				d.has_prev_oh = true;
				d.prev_oh = oh->second;
				decs.push_back(d);
				st.open_holds.erase(oh);
				if (ob_out[oi] == OUT_SAME) {
					ob_out[oi] = OUT_HOLD;
				}
			}
			continue;
		}
		// an output: ABSENT_OUT and 1-crossing packed-splitter parity learning when !S.taught
		if (o.n > 0 && si >= 0 && size_t(si) < eng.sides.size() && !learned_sides.count(si) &&
				(st.evidence_mask & 1) != 0) {
			const SplitSide &S = eng.sides[size_t(si)];
			const int oh = role - 2;
			if (!S.taught && S.out_prio < 0 && S.filter == 0 && (oh == 0 || oh == 1)) {
				const SideLines sl = side_lines(eng, J);
				for (int64_t q = o.n - 1; q >= 0; --q) {
					const uint64_t ruid = uint64_t(flat[o.at + q * 4]);
					if (ruid == 0 || provisional(ruid) || hinted.count(ruid)) {
						continue;
					}
					Loc where;
					if (sl.out[1 - oh] >= 0 && find_in_line(eng, sl.out[1 - oh], ruid, where) &&
							where.put_tick >= 0 && where.put_tick <= o.tick &&
							o.tick - where.put_tick < int64_t(eng.held()) &&
							(where.from_line == sl.in[0] || where.from_line == sl.in[1])) {
						Dec d;
						d.kind = 0;
						d.side = si;
						d.half = oh;
						d.fate.uid = ruid;
						d.fate.out = int8_t(oh);
						d.fate.at = where.put_tick;
						d.fate.expire = d.fate.at + 2 * window;
						d.tick = o.tick;
						d.key = J.out_key[oh];
						d.ob = int32_t(oi);
						d.outcome = OUT_FATE;
						d.uid = ruid;
						decs.push_back(d);
						hinted.insert(ruid);
						learned_sides.insert(si);
						ob_out[oi] = OUT_FATE;
						break;
					}
					if (sl.out[oh] >= 0 && find_in_line(eng, sl.out[oh], ruid, where) &&
							where.put_tick >= 0 && where.put_tick <= o.tick &&
							(where.from_line == sl.in[0] || where.from_line == sl.in[1])) {
						if (eng.det_cfg.on() && si >= 0 && size_t(si) < eng.sides.size()) {
							SplitSide &S_mut = eng.sides[size_t(si)];
							if (S_mut.pred.topo_gen != eng.topo_gen()) {
								eng.invalidate_side_confidence(S_mut, o.tick, VREASON_TOPOLOGY_CHANGE, false);
							} else {
								const int src_h = (where.from_line == sl.in[0]) ? 0 : 1;
								bool contra = false;
								const bool credited = eng.eliminate_incompatible_states(
										S_mut, ruid, where.put_tick, src_h, oh, o.tick, contra);
								if (credited && !contra) {
									eng.promote_confidence(S_mut, o.tick);
								}
							}
						}
						Dec d;
						d.kind = 3;
						d.side = si;
						d.half = oh;
						d.tick = o.tick;
						d.key = o.piece;
						d.ob = int32_t(oi);
						d.outcome = OUT_FATE;
						d.uid = ruid;
						decs.push_back(d);
						learned_sides.insert(si);
						break;
					}
				}
			}
		}
		if (!(st.evidence_mask & 8)) {
			continue;
		}
		const bool absent_by_place = st.absent_by_place;
		gather(eng, pi, E);
		for (const PItem &e : E) {
			const Line &L = eng.lines[size_t(eng.pieces[size_t(pi)].line)];
			(void)L;
			Loc where;
			if (!find_in_line(eng, eng.pieces[size_t(pi)].line, e.uid, where)) {
				continue;
			}
			if (where.put_tick < 0 || where.put_tick > o.tick || o.tick - where.put_tick >= int64_t(eng.held()) ||
					hinted.count(e.uid)) {
				continue;
			}
			bool in_read = false;
			for (int64_t q = 0; q < o.n && !in_read; ++q) {
				in_read = uint64_t(flat[o.at + q * 4]) == e.uid;
				// (integration) or an item of its kind and stack where the engine has it (within half a gap): the same item
				// under another id (a filling loader's provisional one the reads have not named yet, a relabel to come):
				// the positional compare's business, not a send-back (each one held an input 12 ticks: a packed side
				// fell behind the game for good, track S 7% -> 64% item-ticks off)
				if (!in_read && absent_by_place && int32_t(flat[o.at + q * 4 + 1]) == e.kind &&
						int32_t(flat[o.at + q * 4 + 3]) == e.stack && std::abs(int32_t(flat[o.at + q * 4 + 2]) - e.pos) < GAP / 2) {
					in_read = true;
				}
			}
			if (in_read) {
				continue;
			}
			// which input gave it: prefer item provenance (from_line) directly; fall back to line_at(put_tick - 1) only if unknown
			int32_t src_half = -1;
			const SideLines sl = side_lines(eng, J);
			if (where.from_line >= 0) {
				if (sl.in[0] == where.from_line) {
					src_half = 0;
				} else if (sl.in[1] == where.from_line) {
					src_half = 1;
				}
				// If where.from_line >= 0 matches neither input half, do NOT send back!
			} else {
				for (int h = 0; h < 2 && src_half < 0; ++h) {
					if (sl.in[h] < 0 || where.put_tick - 1 < eng.tick() - int64_t(eng.held())) {
						continue;
					}
					std::vector<Item> its;
					std::vector<int32_t> places;
					std::vector<Block> bl;
					if (eng.line_at(sl.in[h], where.put_tick - 1, its, places, bl) && !its.empty() && its.front().uid == e.uid) {
						src_half = h;
					}
				}
			}
			if (src_half < 0) {
				continue;
			}
			const int32_t dst_oh = role - 2;
			if (eng.det_cfg.local_on()) {
				int32_t found_other = -1;
				Loc other_where;
				if (sl.out[1 - dst_oh] >= 0 && find_in_line(eng, sl.out[1 - dst_oh], e.uid, other_where)) {
					found_other = 1 - dst_oh;
				}
				const bool did_local = eng.localized_split_correction(si, src_half, found_other, e.uid, o.tick,
						o.tick + HOLD_BACK_TICKS);
				if (did_local) {
					if (ob_out[oi] == OUT_SAME) {
						ob_out[oi] = OUT_BACK;
					}
					st.ev_absent_out++;
					st.sendbacks++;
					int32_t &n = st.sendback_n[e.uid];
					n++;
					if (n >= 2) {
						const uint8_t lvl = (si >= 0 && size_t(si) < eng.sides.size() &&
								eng.sides[size_t(si)].pred.confidence >= CONF_STABLE) ? 3 : 5;
						push_ask_leveled(st, J.in_key[src_half], lvl);
						push_ask_leveled(st, J.out_key[dst_oh], lvl);
						n = 0;
						st.sendback_n.erase(e.uid);
					}
					continue;
				}
			}
			Dec d;
			d.kind = 1;
			d.side = si;
			d.half = src_half;
			d.dst_half = dst_oh;
			d.from = where.put_tick;
			d.until = o.tick + HOLD_BACK_TICKS;
			d.tick = o.tick;
			d.key = o.piece;
			d.ob = int32_t(oi);
			d.outcome = OUT_BACK;
			d.back = true;
			d.uid = e.uid;
			decs.push_back(d);
			if (ob_out[oi] == OUT_SAME) {
				ob_out[oi] = OUT_BACK;
			}
			st.ev_absent_out++;
		}
	}
}

static bool has_matching_hold(const Engine &eng, int32_t side, int32_t half, int64_t until, bool cancel_finite) {
	if (side < 0 || size_t(side) >= eng.sides.size() || half < 0 || half > 1) {
		return false;
	}
	for (const Hold &hh : eng.sides[size_t(side)].holds[half]) {
		if (hh.until == INT64_MAX || (cancel_finite && hh.until > until)) {
			return true;
		}
	}
	return false;
}

// The decisions made, in order: into the engine's junction rules. Counted by cause; the rewrite log gets one entry each
// (result 1: they are not a rewrite of a lane the game left alone).
void apply_decisions(Engine &eng, WireStats &st, const std::vector<Dec> &decs, std::vector<int32_t> &ob_events) {
	const bool row_holds = (st.bus_fix & BUS_ROW_HOLDS) != 0;
	const bool batch = row_holds && !decs.empty();
	if (batch) {
		JunctionCalls::begin_batch(eng);
	}
	for (const Dec &d : decs) {
		bool ok = false;
		int64_t cause = RW_FATE;
		if (d.kind == 0) {
			ok = JunctionCalls::add_fate(eng, d.side, d.fate);
			ok ? st.fates++ : st.fates_refused++;
			cause = RW_FATE;
		} else if (d.kind == 1) {
			int64_t from = d.from;
			if (row_holds && !d.back && from <= eng.tick()) {
				if (eng.held() > 0) {
					from = std::max(from, eng.tick() - int64_t(eng.held()) + 1);
				} else if (d.until == HOLD_OPEN) {
					from = eng.tick() + 1;
				}
			}
			ok = JunctionCalls::add_hold(eng, d.side, d.half, from, d.until,
					(d.back && !eng.det_cfg.local_on()) ? 0 : d.uid,
					!d.back && row_holds);
			if (d.back) {
				ok ? st.sendbacks++ : st.sendbacks_refused++;
				cause = RW_BACK;
				int32_t &n = st.sendback_n[d.uid];
				n++;
				if (n >= 2) {
					const WireJunction &J = st.junc[size_t(d.side)];
					if (eng.det_cfg.local_on()) {
						const uint8_t lvl = (d.side >= 0 && size_t(d.side) < eng.sides.size() &&
								eng.sides[size_t(d.side)].pred.confidence >= CONF_STABLE) ? 3 : 5;
						const int64_t in_k = (d.half == 0 || d.half == 1) ? J.in_key[d.half] : -1;
						const int64_t out_k = (d.dst_half == 0 || d.dst_half == 1) ? J.out_key[d.dst_half] : d.key;
						if (in_k >= 0) {
							push_ask_leveled(st, in_k, lvl);
						}
						if (out_k >= 0) {
							push_ask_leveled(st, out_k, lvl);
						}
					} else {
						// the same item sent back twice running: the lanes round the side are read again
						for (int64_t k : { J.in_key[0], J.in_key[1], J.out_key[0], J.out_key[1] }) {
							if (k >= 0) {
								st.asks.push_back(k);
							}
						}
					}
					n = 0;
					st.sendback_n.erase(d.uid);
				}
			} else {
				ok ? st.holds++ : st.holds_refused++;
				cause = RW_HOLD;
			}
		} else if (d.kind == 3) {
			if (d.side >= 0 && size_t(d.side) < st.junc.size()) {
				Event ev;
				ev.tick = d.tick;
				ev.kind = EV_SIDE_BITS;
				ev.mode = 1;
				ev.flags = EVF_WIRE;
				ev.piece = st.junc[size_t(d.side)].unit * 2 + (st.junc[size_t(d.side)].side & 1);
				ev.amount = 1;
				ok = (ev.tick <= eng.tick()) ? (eng.apply_now(ev), true) : eng.add_event(ev);
				cause = RW_FATE;
			}
		} else {
			int64_t actual_until = d.until;
#ifdef LINES_V2_M2_ENGINE
			ok = eng.end_hold(d.side, d.half, d.until, d.all, d.cancel_finite);
			if (!ok && has_matching_hold(eng, d.side, d.half, d.until, d.cancel_finite)) {
				const int64_t ring_min = eng.tick() - int64_t(eng.held()) + 1;
				const int64_t fb_tick = (d.tick + 1 >= ring_min && d.tick > d.until) ? d.tick : eng.tick();
				if (fb_tick > d.until) {
					ok = eng.end_hold(d.side, d.half, fb_tick, d.all, d.cancel_finite);
					if (ok) {
						st.holds_end_fallback++;
						actual_until = fb_tick;
					}
				}
				if (!ok && has_matching_hold(eng, d.side, d.half, std::max(d.until, fb_tick), d.cancel_finite)) {
					st.holds_refused++;
					if (d.has_prev_oh) {
						const int64_t hk = int64_t(d.side) * 2 + d.half;
						if (!st.open_holds.count(hk)) {
							st.open_holds[hk] = d.prev_oh;
						}
					}
				}
			}
			if (JunctionCalls::log_on) {
				CallRec r;
				r.kind = CALL_END_HOLD;
				r.side = d.side;
				r.half = d.half;
				r.a = actual_until;
				r.accepted = ok;
				JunctionCalls::calls_log().push_back(r);
			}
#else
			JunctionCalls::end_hold(eng, d.side, d.half, d.until, d.all, d.cancel_finite);
			ok = true;
#endif
			if (ok) {
				st.hold_ends++;
			}
			cause = RW_HOLD;
		}
		if (d.ob >= 0 && size_t(d.ob) < ob_events.size() && ok) {
			ob_events[size_t(d.ob)]++;
		}
		if (st.rw_on) {
			st.rw.push_back(d.tick);
			st.rw.push_back(d.key);
			st.rw.push_back(cause);
			st.rw.push_back(1);
			st.rw.push_back(0);
			st.rw.push_back(0);
		}
	}
	if (batch) {
		JunctionCalls::end_batch(eng);
	}
}

// A uid for the middle of a swap or shift-front fill (disjoint provisional range, which no read carries).
uint64_t temp_uid() {
	static std::atomic<uint64_t> n{0};
	return PROV_TEMP | (n.fetch_add(1, std::memory_order_relaxed) & 0xFFFFFF);
}

// Equal kinds and stacks in order and one offset of places between the engine's items on a piece and the read's: the
// engine's items take the read's ids (a swap goes through temporary ids). Nothing moves. Returns the items relabelled,
// -1 when it does not apply (an id the read names is on the line already, off this piece).
int relabel_piece(Engine &eng, WireStats &st, int32_t li, const std::vector<PItem> &E, const std::vector<RItem> &R,
		int64_t tick, int64_t piece, bool swap_ok = false) {
	std::vector<std::pair<uint64_t, uint64_t>> pairs;
	std::unordered_set<uint64_t> sources;
	for (size_t q = 0; q < E.size(); ++q) {
		if (E[q].uid != R[q].uid) {
			pairs.push_back({E[q].uid, R[q].uid});
			sources.insert(E[q].uid);
		}
	}
	if (pairs.empty()) {
		return 0;
	}
	// (BUS_LINE_RELABEL) an id the read names on the line off this piece is swapped with it (M2-PLAN 4.2 step 1: "it
	// takes the old one"), when the places are the read's (swap_ok); else refused as before
	bool swapped = false;
	for (const auto &pr : pairs) {
		if (!sources.count(pr.second) && line_has(eng, li, pr.second)) {
			if (!swap_ok) {
				return -1;
			}
			swapped = true;
		}
	}
	if (swapped || (st.bus_fix & BUS_RELABEL_SWAP)) {
		// the engine's relabel is a swap: done in order, the read's ids taken one by one, what each displaced goes where
		// that id was (no temporary ids: one would be left on the item swapped off the piece)
		st.line_relabels += swapped ? 1 : 0;
		std::vector<uint64_t> cur(E.size());
		for (size_t q = 0; q < E.size(); ++q) {
			cur[q] = E[q].uid;
		}
		int n = 0;
		for (size_t q = 0; q < E.size(); ++q) {
			const uint64_t t = R[q].uid;
			if (cur[q] == t) {
				continue;
			}
			if (!JunctionCalls::relabel(eng, tick, piece, cur[q], t)) {
				continue; // refused (another kind or stack has that id): this one stays as it is
			}
			for (size_t j = q + 1; j < E.size(); ++j) {
				if (cur[j] == t) {
					cur[j] = cur[q];
				}
			}
			cur[q] = t;
			n++;
		}
		st.relabels += n;
		return n;
	}
	std::vector<std::pair<uint64_t, uint64_t>> later;
	std::vector<uint64_t> later_from;
	for (const auto &pr : pairs) {
		if (sources.count(pr.second)) {
			const uint64_t t = temp_uid();
			JunctionCalls::relabel(eng, tick, piece, pr.first, t);
			later.push_back({t, pr.second});
			later_from.push_back(pr.first);
		}
	}
	for (const auto &pr : pairs) {
		if (!sources.count(pr.second)) {
			JunctionCalls::relabel(eng, tick, piece, pr.first, pr.second);
		}
	}
	const bool use_temp_back = ((st.bus_fix & BUS_TEMP_BACK) != 0) || (Engine::strict_owner && !Engine::temp_back_off);
	for (size_t q = 0; q < later.size(); ++q) {
		const auto &pr = later[q];
		if (!JunctionCalls::relabel(eng, tick, piece, pr.first, pr.second) && use_temp_back &&
				eng.find_uid(pr.first) >= 0) {
			// (BUS_TEMP_BACK) refused (the read's id is on an item of another kind elsewhere): the temporary id goes back
			// to the item's own, else it stays provisional and the next patch or read drops a real item
			if (eng.find_uid(later_from[q]) < 0 && JunctionCalls::relabel(eng, tick, piece, pr.first, later_from[q])) {
				st.temp_back++;
			}
		}
	}
	st.relabels += int64_t(pairs.size());
	return int(pairs.size());
}


// (quiet_redo) A read of the middle of a draining loader's line held from quiet time alone, the queue in the engine
// packed and standing at the end and the read's first item k slots (64 each) nearer the end in the game: the game took
// k more before it stopped. The guess taken back (the line's history replayed free) and the line held the tick before
// the engine let go of the item now at the game's front (the k-th behind the engine's front). Returns 1 when redone.
int quiet_redo_mid(Engine &eng, int32_t pi, const Ob &o, const int64_t *flat, WireStats &st) {
	if (!st.quiet_redo || !st.sink_stand || st.compare_only || o.type != OBS_READ || o.n <= 0) {
		return 0;
	}
	const Piece &P = eng.pieces[pi];
	if (P.line < 0) {
		return 0;
	}
	const int32_t li = P.line;
	Line &L = eng.lines[li];
	if (L.end != END_SINK || L.sink_free || L.pieces.empty() || L.pieces.front() == pi) {
		return 0;
	}
	const Piece &F = eng.pieces[L.pieces.front()];
	if (F.shape != SHAPE_LOADER || st.edge_owns(F.key, eng.tick())) {
		return 0;
	}
	auto fit = st.front_seen.find(F.key);
	if (fit == st.front_seen.end() || fit->second.quiet_at < 0) {
		return 0;
	}
	const uint64_t x = uint64_t(flat[o.at]);
	const int32_t g = P.off + int32_t(flat[o.at + 2]);
	std::vector<PItem> all;
	line_all(eng, L, all);
	int32_t j = -1;
	for (size_t q = 0; q < all.size(); ++q) {
		if (all[q].uid == x) {
			j = int32_t(q);
			break;
		}
	}
	if (j < 0 || all.empty() || all[0].place != F.off) {
		return 0;
	}
	for (int32_t q = 0; q < j; ++q) {
		if (all[size_t(q) + 1].place - all[size_t(q)].place != GAP) {
			return 0; // (not one packed queue standing at the end: left to the compare)
		}
	}
	const int32_t d = all[size_t(j)].place - g;
	if (d <= 0 || d % GAP != 0 || d / GAP > j) {
		return 0;
	}
	const uint64_t front_uid = all[size_t(d / GAP)].uid;
	Event q;
	q.tick = fit->second.quiet_at;
	q.kind = EV_SINK;
	q.mode = 0;
	q.piece = F.key;
	const int64_t lo = std::max(fit->second.tick >= 0 ? fit->second.tick : q.tick, eng.tick() - int64_t(eng.held()) + 1);
	if (!(Engine::scoped_events ? eng.remove_event_in(q, eng.line_of_piece(q.piece)) : eng.remove_event(q))) {
		return 0;
	}
	fit->second.quiet_at = -1;
	st.quiet_redos++;
	// where the free line let go of front_uid (as sink_seen's stand rule)
	std::vector<Item> its;
	std::vector<int32_t> places;
	std::vector<Block> bl;
	int64_t first = -1;
	bool first_gone = false;
	for (int64_t t = eng.tick(); t >= lo; --t) {
		if (!eng.line_at(li, t, its, places, bl)) {
			break;
		}
		int32_t at_place = -1;
		for (size_t k = 0; k < its.size(); ++k) {
			if (its[k].uid == front_uid) {
				at_place = places[k];
				break;
			}
		}
		const bool gone = at_place < 0;
		if (!gone && at_place > F.off) {
			break;
		}
		first = t;
		first_gone = gone;
	}
	Event e;
	e.tick = first < 0 ? o.tick : (first_gone ? first - 1 : first);
	e.tick = std::max(e.tick, eng.tick() - int64_t(eng.held()) + 1);
	e.kind = EV_SINK;
	e.mode = 0;
	e.flags = EVF_WIRE;
	e.piece = F.key;
	if (e.tick >= eng.tick() || !(Engine::scoped_events ? eng.add_event_in(e, eng.line_of_piece(e.piece)) : eng.add_event(e))) {
		e.tick = eng.tick();
		eng.apply_now(e);
	}
	return 1;
}

// (--belt-v2-sink-mid-free=on|off) A packed read on a non-front piece of a held END_SINK SHAPE_LOADER line whose
// front block rests packed at the sink end, showing >= 2 matched items moved strictly forward by the same
// d <= -L.speed (after quiet_redo_mid has handled any slot-aligned quiet guess), proves the loader restarted
// draining before its own front read arrived. Also refreshes front_seen while waiting for the first real front read.
int sink_mid_free(Engine &eng, int32_t pi, const Ob &o, const int64_t *flat, WireStats &st,
		std::unordered_set<int64_t> &seen_fronts) {
	if (!st.sink_mid_free || st.compare_only || o.type != OBS_READ || o.n < 2) {
		return 0;
	}
	const Piece &P = eng.pieces[size_t(pi)];
	if (P.line < 0) {
		return 0;
	}
	const int32_t li = P.line;
	Line &L = eng.lines[size_t(li)];
	if (L.end != END_SINK || L.sink_budget >= 0 || L.pieces.empty() || L.pieces.front() == pi) {
		return 0;
	}
	const Piece &F = eng.pieces[size_t(L.pieces.front())];
	if (F.shape != SHAPE_LOADER || P.shape == SHAPE_HIDDEN || L.speed <= 0 || st.edge_owns(F.key, eng.tick())) {
		return 0;
	}
	auto fit = st.front_seen.find(F.key);
	if (fit != st.front_seen.end() && fit->second.tick >= o.tick) {
		return 0;
	}
	// Require the read items to be packed (adjacent gaps == GAP).
	for (int64_t q = 0; q + 1 < o.n; ++q) {
		const int32_t p0 = int32_t(flat[o.at + q * 4 + 2]);
		const int32_t p1 = int32_t(flat[o.at + (q + 1) * 4 + 2]);
		if (p1 - p0 != GAP) {
			return 0;
		}
	}
	if (L.sink_free) {
		// Already freed by sink_mid_free awaiting a real front read: keep front_seen alive while packed read isn't stopped at 0.
		if (fit != st.front_seen.end() && fit->second.uid == 0 && fit->second.pos < 0 &&
				int32_t(flat[o.at + 2]) != 0) {
			fit->second.tick = o.tick;
			seen_fronts.insert(F.key);
		}
		return 0;
	}
	if (L.blocks.empty() || L.blocks.front().place != F.off) {
		return 0;
	}
	static thread_local std::vector<PItem> all;
	line_all(eng, L, all);
	if (all.empty() || all[0].place != F.off) {
		return 0;
	}
	int32_t matched = 0;
	int32_t d_common = 0;
	int32_t max_j = -1;
	for (int64_t q = 0; q < o.n; ++q) {
		const uint64_t uid = uint64_t(flat[o.at + q * 4]);
		const int32_t g = P.off + int32_t(flat[o.at + q * 4 + 2]);
		int32_t j = -1;
		for (size_t k = 0; k < all.size(); ++k) {
			if (all[k].uid == uid) {
				j = int32_t(k);
				break;
			}
		}
		if (j < 0) {
			continue;
		}
		const int32_t d = g - all[size_t(j)].place;
		if (matched == 0) {
			d_common = d;
		} else if (d != d_common) {
			return 0;
		}
		matched++;
		if (j > max_j) {
			max_j = j;
		}
	}
	if (matched < 2 || d_common > -L.speed || std::abs(d_common) >= 4 * GAP) {
		return 0;
	}
	for (int32_t k = 0; k < max_j; ++k) {
		if (all[size_t(k) + 1].place - all[size_t(k)].place != GAP) {
			return 0;
		}
	}
	const int64_t back_ticks = int64_t((-d_common) / L.speed);
	int64_t at = o.tick - back_ticks;
	if (fit != st.front_seen.end() && fit->second.tick >= 0) {
		at = std::max(at, fit->second.tick + 1);
	}
	at = std::max(at, eng.tick() - int64_t(eng.held()) + 1);
	Event e;
	e.tick = std::min(at, eng.tick());
	e.kind = EV_SINK;
	e.mode = 1;
	e.flags = EVF_WIRE;
	e.piece = F.key;
	e.pos = 0;
	if (e.tick >= eng.tick() || !(Engine::scoped_events ? eng.add_event_in(e, li) : eng.add_event(e))) {
		e.tick = eng.tick();
		eng.apply_now(e);
	}
	WireStats::FrontSeen &fs = st.front_seen[F.key];
	fs.uid = 0;
	fs.pos = -1;
	fs.tick = o.tick;
	fs.quiet_at = -1;
	seen_fronts.insert(F.key);
	st.sink_frees++;
	st.sink_mid_frees++;
	st.sink_guess.erase(F.key);
	st.sink_confirmed_free.insert(F.key);
	return 1;
}

// (--belt-v2-sink-trace=<file>) one text line per event of a sink lane's hold, appended; off when the path is empty
static void sink_trace_line(const WireStats &st, const char *what, int64_t tick, int64_t key, const char *fmt_extra, int64_t a,
		int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) {
	if (st.sink_trace.empty()) {
		return;
	}
	FILE *fp = std::fopen(st.sink_trace.c_str(), "a");
	if (fp == nullptr) {
		return;
	}
	std::fprintf(fp, "%s t=%lld key=%lld %s %lld %lld %lld %lld %lld %lld\n", what, (long long)tick, (long long)key, fmt_extra,
			(long long)a, (long long)b, (long long)c, (long long)d, (long long)e, (long long)f);
	std::fclose(fp);
}

// A sink line's front as an observation on its front piece shows it: standing twice -> hold, moving -> let go.
int sink_seen(Engine &eng, int32_t pi, const Ob &o, const int64_t *flat, WireStats &st) {
	if (st.compare_only) {
		return 0;
	}
	const Piece &P = eng.pieces[pi];
	if (P.line < 0) {
		return 0;
	}
	Line &L0 = eng.lines[P.line];
	if (L0.end != END_SINK || L0.pieces.front() != pi) {
		return 0;
	}
	uint64_t uid = 0;
	int32_t pos = -1;
	if (o.type == OBS_WALL) {
		uid = uint64_t(flat[o.at]);
		pos = int32_t(flat[o.at + 1]);
	} else {
		for (int64_t q = 0; q < o.n; ++q) {
			const int64_t *r = flat + o.at + q * 4;
			if (pos < 0 || r[2] < pos) {
				uid = uint64_t(r[0]);
				pos = int32_t(r[2]);
			}
		}
	}
	if (st.edge_owns(P.key, eng.tick())) {
		// (edge flow) the bridge's runs decide this lane's holds: its front noted only
		st.front_seen[P.key] = {uid, pos, o.tick};
		st.edge_skips++;
		return 0;
	}
	WireStats::FrontSeen fs = st.front_seen[P.key];
	// (quiet_redo) a hold from quiet time alone, and this read shows the front standing with another item than the
	// engine's: the guess was wrong (the game took more, or fewer, before it stopped). Taken back, the line's history
	// replayed free, so the stand rule below holds it where the engine had this read's front item reach the end.
	if (st.quiet_redo && st.sink_stand && !L0.sink_free && fs.quiet_at >= 0 && P.shape == SHAPE_LOADER && pos >= 0 &&
			(pos == 0 || (st.stand_early && Engine::drain_loaders && Engine::drain_takes(pos + L0.speed, L0.speed)))) {
		std::vector<PItem> v;
		gather(eng, pi, v);
		uint64_t efront = 0;
		int32_t epos = INT32_MAX;
		for (const PItem &p : v) {
			if (p.pos < epos) {
				epos = p.pos;
				efront = p.uid;
			}
		}
		if (efront != uid) {
			Event q;
			q.tick = fs.quiet_at;
			q.kind = EV_SINK;
			q.mode = 0;
			q.piece = P.key;
			if (Engine::scoped_events ? eng.remove_event_in(q, eng.line_of_piece(q.piece)) : eng.remove_event(q)) {
				st.quiet_redos++;
			}
		}
		fs.quiet_at = -1;
	}
	Line &L = eng.lines[P.line];
	int want = -1; // 0 hold, 1 free
	if (pos < 0) {
		want = 1; // nothing on the front piece: whatever reached the end went
	} else if (fs.tick >= 0 && o.tick > fs.tick) {
		if (fs.uid == uid && fs.pos == pos) {
			want = 0;
		} else if (!st.sink_guess_new && P.shape != SHAPE_LOADER && fs.pos < 0 && pos >= 0) {
			// Item walked onto a previously empty boundary piece: still no draining evidence.
			want = -1;
		} else if (fs.uid != uid || pos < fs.pos) {
			want = 1;
		}
	}
	st.front_seen[P.key] = {uid, pos, o.tick};
	// (sink_guess_backdate) two reads of the same front standing confirm a start guess: it is a real hold from then on
	bool was_guess = st.sink_guess_backdate && st.sink_guess.count(P.key) != 0;
	int64_t guess_tick = was_guess ? st.sink_guess[P.key] : -1;
	if (was_guess && (want == 0 || (guess_tick >= 0 && o.tick - guess_tick > int64_t(eng.window())))) {
		st.sink_guess.erase(P.key);
		if (want != 0) {
			was_guess = false;
			guess_tick = -1;
		}
	}
	// (sink_stand) A draining loader takes every item the tick it reaches the lane's end: one read standing there is
	// a loader that stopped. Held from the tick the engine had that item reach the end (gone, or at the end, in its
	// own history since the read before), so the items the game kept are kept and the ones it took stay taken.
	int64_t stand_at = -1;
	// (stand_early) the game's draining loader takes the item the tick after it is seen at DRAIN_SEEN or less: a front
	// read at DRAIN_SEEN - speed or less (it was at DRAIN_SEEN or less a tick before, the walk moving it `speed` a tick)
	// is one it did not take, so the loader has stopped. Before (pos 0 only), a read of the stop a few ticks in (the
	// bridge reads a loader every 6 ticks) let the engine drain on till 18 quiet ticks, the queue short behind it.
	const bool stand_pos = pos == 0 ||
			(st.stand_early && Engine::drain_loaders && pos >= 0 && Engine::drain_takes(pos + L.speed, L.speed));
	if (st.sink_stand && stand_pos && L.sink_free && P.shape == SHAPE_LOADER) {
		want = 0;
		const int64_t lo = std::max(fs.tick >= 0 ? fs.tick : o.tick, eng.tick() - int64_t(eng.held()) + 1);
		static thread_local std::vector<Item> its;
		static thread_local std::vector<int32_t> places;
		static thread_local std::vector<Block> bl;
		static thread_local Engine::UndoIndex ix;
		int64_t first = -1;
		bool first_gone = false;
		const int64_t cur_t = eng.tick();
		bool stop = false;
		if (cur_t >= lo && eng.line_at(P.line, cur_t, its, places, bl)) {
			int32_t at_place = -1;
			for (size_t q = 0; q < its.size(); ++q) {
				if (its[q].uid == uid) {
					at_place = places[q];
					break;
				}
			}
			const bool gone = at_place < 0;
			if (!gone && at_place > P.off) {
				stop = true;
			} else {
				first = cur_t;
				first_gone = gone;
			}
		} else {
			stop = true;
		}
		if (!stop && cur_t - 1 >= lo) {
			eng.build_undo_index(ix);
			for (int64_t t = cur_t - 1; t >= lo; --t) {
				if (!eng.line_at_ix(ix, P.line, t, its, places, bl)) {
					break;
				}
				int32_t at_place = -1;
				for (size_t q = 0; q < its.size(); ++q) {
					if (its[q].uid == uid) {
						at_place = places[q];
						break;
					}
				}
				const bool gone = at_place < 0;
				if (!gone && at_place > P.off) {
					break;
				}
				first = t;
				first_gone = gone;
			}
		}
		// (gone at `first`: taken in the step to it, so held from the tick before; at the end: held from then)
		stand_at = first < 0 ? o.tick : (first_gone ? first - 1 : first);
		st.sink_stands++;
	} else if (st.stand_hold && st.sink_stand && stand_pos && !L.sink_free && P.shape == SHAPE_LOADER) {
		// (stand_early: also a front walking on to the end, read nearer it than before but not taken: still stopped)
		// (stand_hold) held already and the front still at the end: still standing, whatever item it is (a hold from
		// quiet time came before the game's last takes; the read's compare puts the queue right). Before, a new front
		// item read as moving let the line go and it drained on till the next quiet hold.
		want = 0;
	}
	// (edge flow: a line under a run's budget, its owner gone, counts as held)
	const int32_t wall = (Engine::sink_wall_hold && P.shape != SHAPE_LOADER && pos > 0 && pos < GAP) ? pos : 0;
	const bool is_free = L.sink_free && L.sink_budget < 0;
	const bool same_state = (want == 1) == is_free;
	const bool wall_update = Engine::sink_wall_hold && want == 0 && !L.sink_free && L.sink_wall != wall;
	if (want < 0 || (same_state && !wall_update)) {
		return 0;
	}
	// Back-dated within the rewind window: a hold to the first of the two observations that saw the front stand; a
	// let-go to the tick the game's front item would have had to start to be where the observation has it, the line
	// standing in the engine meanwhile (never before the observation that saw it stand).
	int64_t at = o.tick;
	bool found_lag = false;
	bool use_ew_budget = false;
	bool creeping = false;
	int32_t ew_amount = 0;
	if (wall_update && same_state) {
		at = o.tick;
	} else if (stand_at >= 0) {
		at = stand_at;
	} else if (want == 0) {
		at = fs.tick;
	} else if (pos >= 0 && L.speed > 0) {
		std::vector<PItem> all;
		line_all(eng, L, all);
		// (sink_guess_backdate) a start guess was never seen standing by the read before: the let-go may go back to the guess
		const int64_t low = (was_guess && guess_tick >= 0) ? std::min(fs.tick >= 0 ? fs.tick : guess_tick, guess_tick) : fs.tick;
		int32_t uid_idx = -1;
		for (size_t q = 0; q < all.size(); ++q) {
			if (all[q].uid == uid) {
				uid_idx = int32_t(q);
				const int32_t d = all[q].place - (P.off + pos);
				if (d > 0) {
					at = std::max(low, o.tick - int64_t(d / L.speed));
					found_lag = true;
				}
				break;
			}
		}
		// (creep_budget) A read or a wall that shows the lane slower than half the belt's speed since the one before: it goes as
		// far as that shows and stands. A wall with the same front item a little further on had no limit at all.
		if (st.creep_budget && P.shape != SHAPE_LOADER && uid_idx >= 0 && fs.uid != 0 && fs.tick >= 0 && o.tick > fs.tick) {
			const int32_t d = std::max<int32_t>(0, all[size_t(uid_idx)].place - (P.off + pos));
			// (a lane that runs shows its front place at every wall, the item named only when it is read: a full one that went two
			// items and 16 on names the same item 16 further on. Such a way, at full speed but for whole items, is no creeping)
			const int64_t full = int64_t(L.speed) * (o.tick - fs.tick);
			const bool runs = o.type == OBS_WALL && uid == fs.uid && full >= GAP && (full - (fs.pos - pos)) % GAP == 0;
			st.creep_runs += runs && 2 * int64_t(d) < full;
			if (!runs && 2 * int64_t(d) < full) {
				if (d == 0) {
					st.creep_stays++; // (the engine has that item there already, or past it: the line stays held)
					return 0;
				}
				creeping = true;
				use_ew_budget = true;
				st.creep_lets++;
				// (each item that leaves on the way costs its place on the tick it leaves, plus 1: the budget's measure)
				ew_amount = d;
				for (int32_t q = 0; q < uid_idx; ++q) {
					ew_amount += all[size_t(q)].place % L.speed + 1;
				}
			}
		}
		if (!creeping && st.ew_budget && o.type == OBS_WALL && P.shape != SHAPE_LOADER && fs.tick >= 0 && fs.uid != 0 && fs.uid != uid) {
			use_ew_budget = true;
			const int32_t target = P.off + pos;
			if (uid_idx == 0) {
				ew_amount = std::max<int32_t>(0, all[0].place - target);
			} else if (uid_idx == 1) {
				ew_amount = (all[0].place + 1) + std::max<int32_t>(0, all[1].place - target);
			} else if (!all.empty()) {
				ew_amount = std::min<int32_t>(all[0].place + 1, 2 * GAP);
			} else {
				ew_amount = GAP;
			}
		}
	} else if (st.ew_budget && o.type == OBS_WALL && want == 1 && P.shape != SHAPE_LOADER &&
			fs.tick >= 0 && fs.uid != 0 && fs.uid != uid && pos >= 0) {
		use_ew_budget = true;
		ew_amount = GAP;
	}
	if (want == 1 && was_guess && guess_tick >= 0 && stand_at < 0 && !found_lag) {
		// (sink_guess_backdate) the read finds a guessed lane moving and the engine's item is not behind where the read has
		// it (or is not on the line): the guess was wrong from its making
		at = guess_tick;
		st.sink_guess_frees++;
	} else if (want == 1 && was_guess && found_lag) {
		st.sink_guess_frees++;
	}
	if (!found_lag && want == 1 && stand_at < 0 && st.sink_start_free && fs.tick < 0 && L.stand_still) {
		// (sink_start_free) a lane no read had shown stood as a guess when it was made, and its first read finds it
		// moving: the guess was wrong from the start, so it is let go from when the line was made, not from this
		// read (else what it held back meanwhile, a splitter's crossings refused for room, stays wrong)
		at = L.born >= 0 ? L.born : 0;
		st.sink_start_frees++;
	}
	at = std::max(at, eng.tick() - int64_t(eng.held()) + 1);
	Event e;
	e.tick = std::min(at, eng.tick());
	e.kind = EV_SINK;
	e.mode = use_ew_budget ? uint8_t(2) : uint8_t(want);
	e.flags = EVF_WIRE;
	e.piece = P.key;
	e.pos = (want == 0) ? wall : 0;
	e.amount = use_ew_budget ? ew_amount : 0;
	if (e.tick >= eng.tick() || !(Engine::scoped_events ? eng.add_event_in(e, eng.line_of_piece(e.piece)) : eng.add_event(e))) {
		e.tick = eng.tick();
		eng.apply_now(e);
	}
	if (want == 0) {
		st.sink_holds++;
		st.sink_confirmed_free.erase(P.key);
	} else {
		st.sink_frees++;
		st.sink_guess.erase(P.key);
		if (!creeping) {
			st.sink_confirmed_free.insert(P.key);
		}
	}
	sink_trace_line(st, "seen", eng.tick(), P.key, "uid,pos,fs_tick,fs_uid,fs_pos,want", int64_t(uid), pos, fs.tick, int64_t(fs.uid),
			fs.pos, want);
	sink_trace_line(st, "  ->", e.tick, P.key, "read_tick,at,guess,stand_at,free_before,still", o.tick, at, guess_tick, stand_at,
			L.sink_free ? 1 : 0, L.stand_still ? 1 : 0);
	return 1;
}

} // namespace

void Wire::set_junctions(WireStats &st, const int64_t *flat, int64_t size) {
	struct SavedHold {
		WireJunction j;
		int32_t half;
		WireStats::OpenHold oh;
	};
	std::unordered_map<int64_t, std::vector<SavedHold>> saved_holds;
	if ((st.bus_fix & BUS_ROW_HOLDS) && !st.open_holds.empty()) {
		for (const auto &kv : st.open_holds) {
			const int32_t old_idx = int32_t(kv.first / 2);
			const int32_t h = int32_t(kv.first % 2);
			if (old_idx >= 0 && size_t(old_idx) < st.junc.size()) {
				const WireJunction &OJ = st.junc[size_t(old_idx)];
				saved_holds[OJ.unit * 2 + OJ.side].push_back({ OJ, h, kv.second });
			}
		}
	}
	struct SavedFlow {
		WireJunction j;
		int32_t half;
		WireStats::RowFlow rf;
	};
	std::unordered_map<int64_t, std::vector<SavedFlow>> saved_flow;
	if ((st.bus_fix & (BUS_ROW_FLOW | BUS_ROW_FLOW_FREE | BUS_ROW_FLOW_STAND | BUS_ROW_FLOW_ADAPTIVE)) && !st.row_flow.empty()) {
		for (const auto &kv : st.row_flow) {
			const int32_t old_idx = int32_t(kv.first / 2);
			const int32_t h = int32_t(kv.first % 2);
			if (old_idx >= 0 && size_t(old_idx) < st.junc.size()) {
				const WireJunction &OJ = st.junc[size_t(old_idx)];
				saved_flow[OJ.unit * 2 + OJ.side].push_back({ OJ, h, kv.second });
			}
		}
	}
	st.junc.clear();
	st.jside.clear();
	st.jrole.clear();
	st.open_holds.clear();
	st.kept_tick.clear();
	st.date_read.clear();
	st.row_flow.clear();
	st.sendback_n.clear();
	for (int64_t i = 0; i + 6 <= size; i += 6) {
		WireJunction J;
		J.unit = flat[i];
		J.side = int32_t(flat[i + 1]);
		J.in_key[0] = flat[i + 2];
		J.in_key[1] = flat[i + 3];
		J.out_key[0] = flat[i + 4];
		J.out_key[1] = flat[i + 5];
		const int32_t idx = int32_t(st.junc.size());
		st.junc.push_back(J);
		const int64_t sk = J.unit * 2 + J.side;
		st.jside[sk] = idx;
		for (int h = 0; h < 2; ++h) {
			if (J.in_key[h] >= 0) {
				st.jrole[J.in_key[h]] = { idx, h };
			}
			if (J.out_key[h] >= 0) {
				st.jrole[J.out_key[h]] = { idx, 2 + h };
			}
		}
		if (!saved_holds.empty()) {
			auto sit = saved_holds.find(sk);
			if (sit != saved_holds.end()) {
				for (const SavedHold &sh : sit->second) {
					if (sh.j.in_key[0] == J.in_key[0] && sh.j.in_key[1] == J.in_key[1] &&
							sh.j.out_key[0] == J.out_key[0] && sh.j.out_key[1] == J.out_key[1]) {
						st.open_holds[int64_t(idx) * 2 + sh.half] = sh.oh;
					}
				}
			}
		}
		if (!saved_flow.empty()) {
			auto fit = saved_flow.find(sk);
			if (fit != saved_flow.end()) {
				for (const SavedFlow &sf : fit->second) {
					if (sf.j.in_key[0] == J.in_key[0] && sf.j.in_key[1] == J.in_key[1] &&
							sf.j.out_key[0] == J.out_key[0] && sf.j.out_key[1] == J.out_key[1]) {
						st.row_flow[int64_t(idx) * 2 + sf.half] = sf.rf;
					}
				}
			}
		}
	}
	// Prune cached splitter input reads for pieces that are no longer splitter inputs
	for (auto it = st.last_in_read.begin(); it != st.last_in_read.end();) {
		auto jr = st.jrole.find(it->first);
		if (jr == st.jrole.end() || jr->second.second > 1) {
			it = st.last_in_read.erase(it);
		} else {
			++it;
		}
	}
}

void Wire::piece_items(const Engine &eng, int64_t piece, std::vector<int64_t> &out) {
	out.clear();
	const int32_t pi = eng.piece_index(piece);
	if (pi < 0) {
		return;
	}
	std::vector<PItem> v;
	gather(eng, pi, v);
	for (const PItem &p : v) {
		out.push_back(int64_t(p.uid));
		out.push_back(p.kind);
		out.push_back(p.stack);
		out.push_back(p.pos);
	}
}

void Wire::snapshot(const Engine &eng, std::vector<SnapItem> &out, bool hidden_gap) {
	out.clear();
	std::vector<PItem> all;
	for (const Line &L : eng.lines) {
		line_all(eng, L, all);
		for (size_t i = 0; i < all.size(); ++i) {
			const PItem &p = all[i];
			const int32_t pi = eng.piece_at(L, p.place);
			if (pi < 0) {
				continue;
			}
			SnapItem s;
			s.piece = eng.pieces[pi].key;
			s.pos = p.place - eng.pieces[pi].off;
			s.uid = p.uid;
			s.kind = p.kind;
			s.stack = p.stack;
			s.spoil_tick = p.spoil_tick;
			if (i > 0 && p.observed_gap > 0 && p.observed_gap < GAP &&
					gap_shape_ok(eng.pieces[size_t(pi)].shape, hidden_gap) &&
					eng.piece_at(L, all[i - 1].place) == pi && p.place - all[i - 1].place == p.observed_gap) {
				s.observed_gap = p.observed_gap;
			}
			out.push_back(s);
		}
	}
}

struct SinkSaved {
	int state = 1;
	int32_t wall = 0;
	bool confirmed = false;
	bool confirmed_free = false;
};

// (BUS_SINK_KEEP / --belt-v2-sink-inherit) the sink lines' state before the lines are made again (rebuild or patch):
// mapped both by front piece key (exact match) and by every member piece key (to inherit state across walk extend/shrink)
static void sink_state_before(const Engine &eng, const WireStats *st, std::unordered_map<int64_t, SinkSaved> &was_free,
		std::unordered_map<int64_t, SinkSaved> &piece_was, std::unordered_map<int64_t, int32_t> *was_unread = nullptr) {
	for (const Line &L : eng.lines) {
		if (was_unread != nullptr && L.unread_ext_count > 0) {
			for (int32_t pi : L.pieces) {
				const Piece &P = eng.pieces[size_t(pi)];
				if (P.unread_ext) {
					(*was_unread)[P.key] = P.ext_wall;
				}
			}
		}
		if (L.end == END_SINK && !L.pieces.empty()) {
			const Piece &F = eng.pieces[size_t(L.pieces.front())];
			int32_t wall = L.sink_wall;
			const bool truly_free = L.sink_free && L.sink_budget < 0;
			if (!truly_free && wall == 0 && L.stand_still && !L.blocks.empty()) {
				const int32_t d = L.blocks.front().place - F.off;
				if (d > 0 && d < GAP) {
					wall = d;
				}
			}
			const bool conf = !truly_free && F.shape != SHAPE_LOADER;
			const bool cf = truly_free && (st == nullptr || st->sink_guess_new || st->sink_confirmed_free.count(F.key) != 0 || st->edge_owns(F.key, eng.tick()));
			// front/piece -> 1 free, 0 held, 2 held standing still
			const SinkSaved sv{ truly_free ? 1 : (L.stand_still ? 2 : 0), truly_free ? 0 : wall, conf, cf };
			was_free[F.key] = sv;
			for (int32_t pi : L.pieces) {
				piece_was[eng.pieces[size_t(pi)].key] = sv;
			}
		}
	}
}

// (BUS_SINK_KEEP / --belt-v2-sink-inherit) after the lines were made again: a held sink stays held (with its sink_wall);
// an extended or shrunk END_SINK inherits held/free from its surviving pieces instead of resetting to sink_free or guessing stand_still
static void sink_state_after(Engine &eng, const std::unordered_map<int64_t, SinkSaved> &was_free,
		const std::unordered_map<int64_t, SinkSaved> &piece_was, WireStats &st, bool guess_new) {
	for (Line &L : eng.lines) {
		if (L.end != END_SINK || L.pieces.empty()) {
			continue;
		}
		const Piece &F = eng.pieces[size_t(L.pieces.front())];
		auto it = was_free.find(F.key);
		if (it != was_free.end()) {
			if (it->second.state != 1 && L.sink_free) {
				L.sink_free = false;
				L.stand_still = it->second.state == 2;
				L.sink_wall = Engine::sink_wall_hold ? it->second.wall : 0;
				st.sink_kept++;
				sink_trace_line(st, "kept", eng.tick(), F.key, "state,born,guess,-,-,-", it->second.state, L.born,
						st.sink_guess.count(F.key) ? st.sink_guess[F.key] : -1, 0, 0, 0);
			} else if (st.sink_hold_rebuild && !st.sink_guess_new && guess_new && F.shape != SHAPE_LOADER && it->second.state == 1 && !it->second.confirmed_free &&
					L.sink_free && !st.edge_owns(F.key, eng.tick())) {
				L.sink_free = false;
				L.stand_still = !L.blocks.empty() && L.blocks.front().place < F.length;
				L.sink_wall = 0;
				st.sink_kept++;
			}
		} else {
			bool inherited = false;
			if (st.sink_inherit) {
				SinkSaved sv{};
				bool found = false;
				for (int32_t pi : L.pieces) {
					auto wit = was_free.find(eng.pieces[size_t(pi)].key);
					if (wit != was_free.end()) {
						sv = wit->second;
						found = true;
						break;
					}
				}
				if (!found) {
					for (int32_t pi : L.pieces) {
						auto pit = piece_was.find(eng.pieces[size_t(pi)].key);
						if (pit != piece_was.end()) {
							sv = pit->second;
							found = true;
							break;
						}
					}
				}
				// Never inherit FREE from upstream onto a newly extended downstream front:
				// hold unobserved new extensions until a read confirms motion.
				if (found && (sv.state != 1 || (piece_was.count(F.key) && (st.sink_guess_new || sv.confirmed_free)))) {
					inherited = true;
					if (sv.state != 1 && L.sink_free) {
						L.sink_free = false;
						L.stand_still = true;
						L.sink_wall = 0;
						st.sink_kept++;
						sink_trace_line(st, "inherit", eng.tick(), F.key, "state,born,guess,-,-,-", sv.state, L.born,
								st.sink_guess.count(F.key) ? st.sink_guess[F.key] : -1, 0, 0, 0);
					}
				}
			}
			if (!inherited && st.sink_hold_rebuild && !st.sink_guess_new && F.shape != SHAPE_LOADER && !st.edge_owns(F.key, eng.tick())) {
				st.front_seen.erase(F.key);
				st.sink_confirmed_free.erase(F.key);
				if (guess_new && L.sink_free) {
					L.sink_free = false;
					L.stand_still = !L.blocks.empty() && L.blocks.front().place < F.length;
					st.sink_start_held++;
					if (st.sink_guess_backdate && L.stand_still) {
						st.sink_guess[F.key] = eng.tick();
					}
					sink_trace_line(st, "guess", eng.tick(), F.key, "born,-,-,-,-,-", L.born, 0, 0, 0, 0, 0);
				}
			} else if (!inherited && st.sink_guess_new && guess_new && F.shape != SHAPE_LOADER && !st.front_seen.count(F.key) && L.sink_free &&
					!L.blocks.empty() && L.blocks.front().place < F.length) {
				L.sink_free = false;
				L.stand_still = true;
				st.sink_start_held++;
				if (st.sink_guess_backdate) {
					st.sink_guess[F.key] = eng.tick();
				}
				sink_trace_line(st, "guess", eng.tick(), F.key, "born,-,-,-,-,-", L.born, 0, 0, 0, 0, 0);
			}
		}
	}
}

// (edge flow) the budgets of the sink lines under an `ef` run, by front piece, before the lines are made again; put back
// after (a line made again starts free, which let a held lane leading out drain till the bridge's next run)
static void budgets_before(const Engine &eng, std::unordered_map<int64_t, int32_t> &b) {
	for (const Line &L : eng.lines) {
		if (L.end == END_SINK && L.sink_free && L.sink_budget >= 0 && !L.pieces.empty()) {
			b[eng.pieces[size_t(L.pieces.front())].key] = L.sink_budget;
		}
	}
}

static void budgets_after(Engine &eng, const std::unordered_map<int64_t, int32_t> &b) {
	if (b.empty()) {
		return;
	}
	for (Line &L : eng.lines) {
		if (L.end != END_SINK || L.pieces.empty()) {
			continue;
		}
		auto it = b.find(eng.pieces[size_t(L.pieces.front())].key);
		if (it != b.end()) {
			L.sink_free = true;
			L.sink_budget = it->second;
		}
	}
}

// When a newly streamed chunk contains an item that has already crossed off a guessed END_SINK line
// before a second front read arrived, unfreeze and backdate that END_SINK to its guess tick before
// snapshot()/sink_state_before() so trailing items catch up instead of baking a gap into the stitched line.
static void unfreeze_guessed_sinks(Engine &eng, const std::vector<SnapItem> &fresh,
		const std::vector<int64_t> &fresh_pieces, int64_t tick, WireStats *st) {
	if (st == nullptr || !st->sink_guess_backdate || st->sink_guess.empty() || fresh.empty() || eng.lines.empty()) {
		return;
	}
	std::unordered_map<uint64_t, int64_t> fresh_uid_piece;
	fresh_uid_piece.reserve(fresh.size());
	for (const SnapItem &s : fresh) {
		fresh_uid_piece[s.uid] = s.piece;
	}
	std::unordered_set<int64_t> fp(fresh_pieces.begin(), fresh_pieces.end());
	struct Todo {
		int32_t li;
		int64_t fkey;
		int64_t at;
	};
	std::vector<Todo> todo;
	const int64_t win = int64_t(eng.window());
	for (size_t li = 0; li < eng.lines.size(); ++li) {
		const Line &L = eng.lines[li];
		if (L.end != END_SINK || L.sink_free || !L.stand_still || L.pieces.empty()) {
			continue;
		}
		const int64_t fkey = eng.pieces[size_t(L.pieces.front())].key;
		auto git = st->sink_guess.find(fkey);
		if (git == st->sink_guess.end() || tick - git->second > win) {
			continue;
		}
		bool hit = false;
		for (size_t b = 0; b < L.blocks.size() && !hit; ++b) {
			const Block &B = L.blocks[b];
			int32_t d = B.place;
			for (int32_t k = 0; k < B.count; ++k) {
				if (k > 0) {
					d += L.items[size_t(B.start + k)].gap;
				}
				const Item &it = L.items[size_t(B.start + k)];
				auto fit = fresh_uid_piece.find(it.uid);
				if (fit == fresh_uid_piece.end()) {
					continue;
				}
				const int32_t pi = eng.piece_at(L, d);
				const int64_t cur_piece = (pi >= 0) ? eng.pieces[size_t(pi)].key : -1;
				if (fit->second != cur_piece && !fp.count(cur_piece)) {
					todo.push_back({int32_t(li), fkey, git->second});
					hit = true;
					break;
				}
			}
		}
	}
	if (todo.empty()) {
		return;
	}
	if (tick > eng.tick()) {
		eng.step_to(tick);
	}
	const int64_t min_t = eng.tick() - int64_t(eng.held()) + 1;
	for (const Todo &u : todo) {
		Event e;
		e.tick = std::min(std::max(u.at, min_t), eng.tick());
		e.kind = EV_SINK;
		e.mode = 1;
		e.piece = u.fkey;
		e.pos = 0;
		if (e.tick >= eng.tick() || !(Engine::scoped_events ? eng.add_event_in(e, u.li) : eng.add_event(e))) {
			e.tick = eng.tick();
			eng.apply_now(e);
		}
		st->sink_guess.erase(u.fkey);
		st->sink_guess_frees++;
		sink_trace_line(*st, "unfreeze", eng.tick(), u.fkey, "at,guess,tick,-,-,-", e.tick, u.at, tick, 0, 0, 0);
	}
}

static void sink_ext_after(Engine &eng, const std::unordered_map<int64_t, SinkSaved> &was_free,
		const std::unordered_map<int64_t, int32_t> &was_unread, const std::unordered_set<int64_t> &new_unread,
		const std::unordered_set<int64_t> &fp, const std::unordered_set<int64_t> *deferred_unread, bool hold_unconfirmed) {
	for (Line &L : eng.lines) {
		if (L.pieces.empty()) {
			continue;
		}
		for (int32_t pi : L.pieces) {
			Piece &P = eng.pieces[size_t(pi)];
			if (fp.count(P.key) && (!deferred_unread || !deferred_unread->count(P.key))) {
				P.unread_ext = false;
				P.ext_wall = 0;
			} else if (!P.unread_ext) {
				auto wit = was_unread.find(P.key);
				if (wit != was_unread.end()) {
					P.unread_ext = true;
					P.ext_wall = wit->second;
				}
			}
		}
		if (!new_unread.empty() && L.pieces.size() >= 2) {
			for (size_t k = L.pieces.size(); k-- > 1;) {
				const Piece &F_old = eng.pieces[size_t(L.pieces[k])];
				bool active = false;
				int32_t wall = 0;
				auto fit = was_free.find(F_old.key);
				if (fit != was_free.end() && fit->second.confirmed && fit->second.state != 1) {
					active = true;
					wall = fit->second.wall;
				} else if (F_old.unread_ext && !new_unread.count(F_old.key)) {
					active = true;
					wall = F_old.ext_wall;
				}
				if (!active) {
					continue;
				}
				for (size_t j = 0; j < k; ++j) {
					Piece &Pj = eng.pieces[size_t(L.pieces[j])];
					if (new_unread.count(Pj.key)) {
						bool has_item = false;
						const int32_t lo = Pj.off, hi = Pj.off + Pj.length;
						for (const Block &B : L.blocks) {
							if (B.place < hi && B.place + B.extent >= lo) {
								has_item = true;
								break;
							}
						}
						if (!has_item) {
							Pj.unread_ext = true;
							Pj.ext_wall = wall;
						}
					}
				}
				break;
			}
		}
		if (hold_unconfirmed && L.end == END_SINK && !L.sink_free && !new_unread.empty() && L.pieces.size() >= 2) {
			for (size_t j = 0; j < L.pieces.size(); ++j) {
				Piece &Pj = eng.pieces[size_t(L.pieces[j])];
				if (!new_unread.count(Pj.key)) {
					break;
				}
				if (!Pj.unread_ext) {
					bool has_item = false;
					const int32_t lo = Pj.off, hi = Pj.off + Pj.length;
					for (const Block &B : L.blocks) {
						if (B.place < hi && B.place + B.extent >= lo) {
							has_item = true;
							break;
						}
					}
					if (!has_item) {
						Pj.unread_ext = true;
					}
				}
			}
		}
		int32_t cnt = 0;
		for (int32_t pi : L.pieces) {
			if (eng.pieces[size_t(pi)].unread_ext) {
				cnt++;
			}
		}
		L.unread_ext_count = cnt;
		if (cnt > 0) {
			L.awake = true;
		}
	}
}

void Wire::rebuild_keep(Engine &eng, const std::vector<Piece> &pieces, const std::vector<SnapItem> &fresh,
		const std::vector<int64_t> &fresh_pieces, int64_t tick, WireStats *st,
		const std::unordered_set<int64_t> *deferred_unread) {
	unfreeze_guessed_sinks(eng, fresh, fresh_pieces, tick, st);
	std::vector<SnapItem> old;
	snapshot(eng, old);
	const bool guess_new = st != nullptr && (st->bus_fix & BUS_SINK_KEEP) != 0 && !st->compare_only;
	const bool keep_sink = st != nullptr && (guess_new || st->sink_inherit) && !st->compare_only;
	const bool ext_hold = Engine::sink_ext_hold && st != nullptr && !st->compare_only;
	std::unordered_map<int64_t, SinkSaved> was_free, piece_was;
	std::unordered_map<int64_t, int32_t> was_unread;
	std::unordered_set<int64_t> fp(fresh_pieces.begin(), fresh_pieces.end());
	std::unordered_set<int64_t> new_unread;
	if (keep_sink || ext_hold) {
		sink_state_before(eng, st, was_free, piece_was, ext_hold ? &was_unread : nullptr);
	}
	if (ext_hold) {
		for (const Piece &c : pieces) {
			if (eng.piece_index(c.key) < 0 && (!fp.count(c.key) || (deferred_unread && deferred_unread->count(c.key)))) {
				new_unread.insert(c.key);
			}
		}
	}
	std::unordered_map<int64_t, int32_t> budgets;
	budgets_before(eng, budgets);
	std::unordered_set<uint64_t> fu;
	for (const SnapItem &s : fresh) {
		fu.insert(s.uid);
	}
	std::vector<SnapItem> items;
	items.reserve(old.size() + fresh.size());
	for (const SnapItem &s : old) {
		if (!fp.count(s.piece) && !fu.count(s.uid)) {
			items.push_back(s);
		}
	}
	items.insert(items.end(), fresh.begin(), fresh.end());
	eng.build(pieces, items, tick);
	if (keep_sink) {
		sink_state_after(eng, was_free, piece_was, *st, guess_new); // (the ring is empty after build: nothing to log)
	}
	if (ext_hold) {
		sink_ext_after(eng, was_free, was_unread, new_unread, fp, deferred_unread, st != nullptr && !st->sink_guess_new);
	}
	budgets_after(eng, budgets);
	if (st != nullptr) {
		auto prune_dead = [&](auto &m) {
			for (auto it = m.begin(); it != m.end();) {
				if (eng.piece_index(it->first) < 0) {
					it = m.erase(it);
				} else {
					++it;
				}
			}
		};
		prune_dead(st->front_seen);
		st->stand_seen.clear(); // (every line made again: two reads after it tell of a standing lane)
		prune_dead(st->sink_guess);
		prune_dead(st->edge_owned);
		prune_dead(st->last_in_read);
	}
}

int Wire::patch_keep(Engine &eng, const std::vector<Piece> &chg, const std::vector<int64_t> &rem,
		const std::vector<SnapItem> &fresh, const std::vector<int64_t> &fresh_pieces, int64_t tick, WireStats *st,
		const std::unordered_set<int64_t> *deferred_unread) {
	unfreeze_guessed_sinks(eng, fresh, fresh_pieces, tick, st);
	const bool guess_new = st != nullptr && (st->bus_fix & BUS_SINK_KEEP) != 0 && !st->compare_only;
	const bool keep_sink = st != nullptr && (guess_new || st->sink_inherit) && !st->compare_only;
	const bool ext_hold = Engine::sink_ext_hold && st != nullptr && !st->compare_only;
	std::unordered_map<int64_t, SinkSaved> was_free, piece_was;
	std::unordered_map<int64_t, int32_t> was_unread;
	std::unordered_set<int64_t> fp(fresh_pieces.begin(), fresh_pieces.end());
	std::unordered_set<int64_t> new_unread;
	if (keep_sink || ext_hold) {
		sink_state_before(eng, st, was_free, piece_was, ext_hold ? &was_unread : nullptr);
	}
	std::vector<int64_t> fp_eff;
	const std::vector<int64_t> *fp_use = &fresh_pieces;
	if (ext_hold) {
		for (const Piece &c : chg) {
			if (eng.piece_index(c.key) < 0 && (!fp.count(c.key) || (deferred_unread && deferred_unread->count(c.key)))) {
				new_unread.insert(c.key);
			}
		}
		if (!new_unread.empty() && deferred_unread != nullptr && !deferred_unread->empty()) {
			std::unordered_set<int64_t> keep_deferred;
			for (const Piece &c : chg) {
				if (!deferred_unread->count(c.key) || !new_unread.count(c.next_key)) {
					continue;
				}
				auto fit = was_free.find(c.key);
				if (fit != was_free.end() && fit->second.confirmed && fit->second.state != 1) {
					keep_deferred.insert(c.key);
				}
			}
			if (!keep_deferred.empty()) {
				fp_eff.reserve(fresh_pieces.size());
				for (int64_t k : fresh_pieces) {
					if (!keep_deferred.count(k)) {
						fp_eff.push_back(k);
					}
				}
				fp_use = &fp_eff;
			}
		}
	}
	std::unordered_map<int64_t, int32_t> budgets;
	budgets_before(eng, budgets);
	const int r = eng.patch(chg, rem, fresh, *fp_use, tick);
	if (keep_sink) {
		sink_state_after(eng, was_free, piece_was, *st, guess_new);
	}
	if (ext_hold) {
		sink_ext_after(eng, was_free, was_unread, new_unread, fp, deferred_unread, st != nullptr && !st->sink_guess_new);
	}
	budgets_after(eng, budgets);
	if (st != nullptr && !st->stand_seen.empty()) {
		// (BUS_STAND_FILL) a belt built, turned or mined on a line: a read from before says nothing of the room there is now
		for (const Piece &c : chg) {
			const int32_t pi = eng.piece_index(c.key);
			if (pi >= 0 && eng.pieces[size_t(pi)].line >= 0) {
				for (int32_t q : eng.lines[size_t(eng.pieces[size_t(pi)].line)].pieces) {
					st->stand_seen.erase(eng.pieces[size_t(q)].key);
				}
			}
		}
		for (int64_t rk : rem) {
			st->stand_seen.erase(rk);
		}
	}
	if (st != nullptr) {
		if (r == 1) {
			auto prune_dead = [&](auto &m) {
				for (auto it = m.begin(); it != m.end();) {
					if (eng.piece_index(it->first) < 0) {
						it = m.erase(it);
					} else {
						++it;
					}
				}
			};
			prune_dead(st->front_seen);
			prune_dead(st->sink_guess);
			prune_dead(st->edge_owned);
			prune_dead(st->last_in_read);
		} else if (!rem.empty()) {
			for (int64_t rk : rem) {
				if (eng.piece_index(rk) < 0) {
					st->front_seen.erase(rk);
					st->sink_guess.erase(rk);
					st->edge_owned.erase(rk);
					st->last_in_read.erase(rk);
				}
			}
		}
	}
	return r;
}

static void observe_impl(Engine &eng, const int64_t *flat, int64_t size, int64_t until, std::vector<int64_t> &out,
		WireStats &st);

void WireStats::InputRead::note_front(int64_t tick, int64_t uid) {
	if (tick >= named_tick) {
		named_tick = tick;
		named_uid = uid;
	}
	if (!data.empty() && tick > data[0] && uid != front) {
		changed_at = std::min(changed_at, tick);
		changed_through = std::max(changed_through, tick);
	}
}

void WireStats::InputRead::refresh_front() {
	size_t first = 2;
	for (size_t k = 6; k < data.size(); k += 4) {
		if (data[k + 2] < data[first + 2]) {
			first = k;
		}
	}
	front = data[1] > 0 ? data[first] : 0;
	if (data[0] >= changed_through) {
		changed_at = INT64_MAX;
		changed_through = asked_at = -1;
	}
	if (named_tick > data[0]) {
		note_front(named_tick, named_uid);
	}
}

static void note_input_fronts(WireStats &st, const int64_t *record) {
	const auto side = st.jside.find(record[1]);
	if (side == st.jside.end()) {
		return;
	}
	const WireJunction &j = st.junc[size_t(side->second)];
	const int64_t tick = record[2];
	for (int h = 0; h < 2; ++h) {
		const int64_t front = record[(record[0] == OBS_HINT ? 5 : 4) + h];
		if (front <= 0 || j.in_key[h] < 0) {
			continue;
		}
		st.last_in_read[j.in_key[h]].note_front(tick, front);
	}
}

// (BUS_ROW_HINT_FRONTS, BUS_ROW_TEACH) The packed rows at the offsets `rows` of `flat`, with the hints at `hints`: `buf` gets
// a copy with the rows changed and the hints made of them at its end. False when nothing changes (buf untouched).
static bool rows_with_hints(const WireStats &st, const int64_t *flat, int64_t size, const std::vector<int64_t> &rows,
		const std::vector<int64_t> &hints, std::vector<int64_t> &buf, WireStats &counts) {
	const bool fronts = (st.bus_fix & BUS_ROW_HINT_FRONTS) != 0, teach = (st.bus_fix & BUS_ROW_TEACH) != 0;
	if (rows.empty() || !(fronts || teach)) {
		return false;
	}
	std::unordered_map<int64_t, int64_t> by_side; // unit * 2 + side -> its newest hint's offset
	for (int64_t at : hints) {
		by_side[flat[at + 1]] = at;
	}
	std::vector<int64_t> made;
	bool changed = false;
	for (int64_t at : rows) {
		const auto hint = by_side.find(flat[at + 1]);
		const bool hinted = hint != by_side.end() && flat[hint->second + 2] == flat[at + 2];
		if (hinted) {
			if (fronts && (flat[at + 4] == 0 || flat[at + 5] == 0)) {
				if (!changed) {
					buf.assign(flat, flat + size);
					changed = true;
				}
				buf[size_t(at + 4)] = flat[hint->second + 5];
				buf[size_t(at + 5)] = flat[hint->second + 6];
				counts.row_hint_fronts++;
			}
		} else if (teach && (flat[at + 4] != 0 || flat[at + 5] != 0)) {
			made.insert(made.end(), { OBS_HINT, flat[at + 1], flat[at + 2], 0, 0, flat[at + 4], flat[at + 5] });
			counts.row_taught++;
		}
	}
	if (made.empty()) {
		return changed;
	}
	if (!changed) {
		buf.assign(flat, flat + size);
	}
	buf.insert(buf.end(), made.begin(), made.end());
	return true;
}

void WireStats::note_lane_read(Engine &eng, int64_t key, int64_t tick) {
	ReadTicks &r = lane_reads[key];
	r.at[r.next] = tick;
	r.next = (r.next + 1) & 3;
	std::vector<Event> gone;
	eng.takes_read(key, tick, gone);
	for (const Event &e : gone) {
		if (eng.remove_event(e)) {
			hand_takes_read++;
		}
	}
	if (lane_reads.size() > 8192 && std::abs(tick - lane_reads_swept) > 120) {
		lane_reads_swept = tick;
		for (auto it = lane_reads.begin(); it != lane_reads.end();) {
			int64_t newest = -1;
			for (int64_t t : it->second.at) {
				newest = std::max(newest, t);
			}
			it = newest < tick - 120 ? lane_reads.erase(it) : std::next(it);
		}
	}
}

bool WireStats::hand_pick_read(int64_t a, int64_t b, int64_t tick, int64_t within) {
	hand_reads = true;
	for (int64_t key : { a, b }) {
		auto it = key > 0 ? lane_reads.find(key) : lane_reads.end();
		if (it == lane_reads.end()) {
			continue;
		}
		for (int64_t t : it->second.at) {
			if (t >= 0 && t >= tick - within && t < tick) {
				hand_takes_read++;
				return true;
			}
		}
	}
	return false;
}

// (hand_reads) The packet's own reads, before any is applied (a read `sh` replays is an old one: not noted).
static void note_reads(Engine &eng, const int64_t *flat, int64_t size, WireStats &st) {
	int64_t i = 0;
	while (i + 3 <= size) {
		switch (flat[i]) {
			case OBS_READ: {
				if (i + 4 > size || flat[i + 3] < 0 || flat[i + 3] > (size - i - 4) / 4) {
					return;
				}
				st.note_lane_read(eng, flat[i + 1], flat[i + 2]);
				i += 4 + flat[i + 3] * 4;
				break;
			}
			case OBS_WALL: i += 5; break;
			case OBS_CHECK: i += 8; break;
			case OBS_CHECK_EX: i += 11; break;
			case OBS_HINT: i += 7; break;
			case OBS_ROW: i += 6; break;
			case OBS_HELD: i += 3; break;
			case OBS_HRUN:
				if (i + 10 > size || flat[i + 9] < 1 || flat[i + 9] > size - i - 10) {
					return;
				}
				i += 10 + flat[i + 9];
				break;
			case OBS_SPOIL:
				if (flat[i + 1] < 0 || flat[i + 1] > (size - i - 3) / 2) {
					return;
				}
				i += 3 + flat[i + 1] * 2;
				break;
			default: return;
		}
	}
}

// (M2) `sh` says an input was found as its last `sl` left it: that last read is replayed as a read at the `sh`'s tick (the
// comparison then treats it as any other), and every read of a splitter input is kept for the next one.
void Wire::observe(Engine &eng, const int64_t *flat, int64_t size, int64_t until, std::vector<int64_t> &out,
		WireStats &st) {
	if (st.hand_reads && !st.compare_only) {
		note_reads(eng, flat, size, st);
	}
	if (st.junc.empty() || !st.hints) {
		observe_impl(eng, flat, size, until, out, st);
		return;
	}
	std::vector<int64_t> extra;
	std::vector<int64_t> held; // [piece, tick] of every sh
	std::vector<int64_t> fronts; // offsets evaluated after retaining packet's own full reads
	std::vector<int64_t> rows, hints; // offsets of the packed rows and of the hints
	int64_t i = 0;
	while (i + 3 <= size) {
		const int64_t type = flat[i];
		if (type == OBS_READ) {
			if (i + 4 > size) {
				break;
			}
			const int64_t n = flat[i + 3];
			if (!wirecount::fits(n, i + 4, size, 4)) {
				break;
			}
			auto jr = st.jrole.find(flat[i + 1]);
			if (jr != st.jrole.end() && jr->second.second <= 1) {
				// (the newest read of the piece; the replay is a read at the sh's tick, so it is kept as it was read)
				WireStats::InputRead &read = st.last_in_read[flat[i + 1]];
				auto &keep = read.data;
				if (keep.empty() || keep[0] <= flat[i + 2]) {
					keep.assign(flat + i + 2, flat + i + 4 + n * 4); // [tick, n, items...]
					if (Engine::strict_owner) {
						read.refresh_front();
					}
				}
			}
			i += 4 + n * 4;
		} else if (type == OBS_WALL) {
			i += 5;
		} else if (type == OBS_CHECK) {
			i += 8;
		} else if (type == OBS_CHECK_EX) {
			i += 11;
		} else if (type == OBS_HINT || type == OBS_ROW) {
			const int64_t width = type == OBS_HINT ? 7 : 6;
			if (i + width > size) {
				break;
			}
			if (Engine::strict_owner) {
				fronts.push_back(i);
			}
			(type == OBS_HINT ? hints : rows).push_back(i);
			i += width;
		} else if (type == OBS_HELD) {
			if (i + 3 > size) {
				break;
			}
			held.push_back(flat[i + 1]);
			held.push_back(flat[i + 2]);
			i += 3;
		} else if (type == OBS_HRUN) {
			if (i + 10 > size) {
				break;
			}
			const int64_t n = flat[i + 9];
			if (n < 1 || !wirecount::fits(n, i + 10, size, 1)) {
				break;
			}
			i += 10 + n;
		} else if (type == OBS_SPOIL) {
			if (i + 3 > size) {
				break;
			}
			const int64_t n = flat[i + 1];
			if (!wirecount::fits(n, i + 3, size, 2)) {
				break;
			}
			i += 3 + n * 2;
		} else {
			break;
		}
	}
	for (int64_t at : fronts) {
		note_input_fronts(st, flat + at);
	}
	std::vector<int64_t> with_hints;
	if (rows_with_hints(st, flat, size, rows, hints, with_hints, st)) {
		flat = with_hints.data();
		size = int64_t(with_hints.size());
	}
	if (held.empty()) {
		observe_impl(eng, flat, size, until, out, st);
		return;
	}
	for (size_t q = 0; q + 1 < held.size(); q += 2) {
		auto lr = st.last_in_read.find(held[q]);
		if (lr == st.last_in_read.end() || lr->second.data.size() < 2 || lr->second.data[0] >= held[q + 1]) {
			continue; // (none kept, or the last read is not older than the sh: the compare of it is the update's own)
		}
		WireStats::InputRead &read = lr->second;
		const int64_t tick = held[q + 1];
		if (Engine::strict_owner && read.stale_at(tick)) {
			st.stale_sh++;
			if (read.asked_at < 0 || tick - read.asked_at >= 24) {
				st.asks.push_back(held[q]);
				read.asked_at = tick;
			}
			continue;
		}
		const std::vector<int64_t> &r = read.data;
		extra.push_back(OBS_READ);
		extra.push_back(held[q]);
		extra.push_back(held[q + 1]); // (the tick the game's lane stood as that read had it)
		extra.insert(extra.end(), r.begin() + 1, r.end());
		st.replayed_sh++;
	}
	if (extra.empty()) {
		observe_impl(eng, flat, size, until, out, st);
		return;
	}
	std::vector<int64_t> buf(flat, flat + size);
	buf.insert(buf.end(), extra.begin(), extra.end());
	observe_impl(eng, buf.data(), int64_t(buf.size()), until, out, st);
}

static void observe_impl(Engine &eng, const int64_t *flat, int64_t size, int64_t until, std::vector<int64_t> &out,
		WireStats &st) {
	struct WireEvGuard {
		Engine &eng;
		bool prev;
		explicit WireEvGuard(Engine &e) : eng(e), prev(e.wire_events) { e.wire_events = true; }
		~WireEvGuard() { eng.wire_events = prev; }
	} wire_guard(eng);
	out.clear();
	std::vector<Ob> obs;
	int64_t i = 0;
	while (i + 3 <= size) {
		Ob o;
		o.type = uint8_t(flat[i]);
		o.piece = flat[i + 1];
		o.tick = flat[i + 2];
		o.at = i + 3;
		o.n = 0;
		if (o.type == OBS_READ) {
			if (i + 4 > size) {
				break;
			}
			o.n = flat[i + 3];
			o.at = i + 4;
			if (!wirecount::fits(o.n, o.at, size, 4)) {
				break;
			}
			i = o.at + o.n * 4;
		} else if (o.type == OBS_WALL) {
			if (i + 5 > size) {
				break;
			}
			i += 5;
		} else if (o.type == OBS_CHECK) {
			if (i + 8 > size) {
				break;
			}
			i += 8;
		} else if (o.type == OBS_CHECK_EX) {
			if (i + 11 > size) {
				break;
			}
			i += 11;
		} else if (o.type == OBS_HINT) {
			if (i + 7 > size) {
				break;
			}
			i += 7;
		} else if (o.type == OBS_ROW) {
			if (i + 6 > size) {
				break;
			}
			i += 6;
		} else if (o.type == OBS_HELD) {
			i += 3;
		} else if (o.type == OBS_HRUN) {
			if (i + 10 > size) {
				break;
			}
			o.n = flat[i + 9];
			if (o.n < 1 || !wirecount::fits(o.n, i + 10, size, 1)) {
				break;
			}
			i += 10 + o.n;
		} else if (o.type == OBS_SPOIL) {
			const int64_t n = o.piece;
			if (!wirecount::fits(n, i + 3, size, 2)) {
				break;
			}
			if (st.sp_map.size() > 16384) {
				const int64_t lim = eng.tick() - int64_t(eng.window());
				for (auto sit = st.sp_map.begin(); sit != st.sp_map.end();) {
					if (sit->second < lim || !eng.uid_known(sit->first)) {
						sit = st.sp_map.erase(sit);
					} else {
						++sit;
					}
				}
				if (st.sp_map.size() > 65536) {
					st.sp_map.clear();
				}
			}
			for (int64_t j = 0; j < n; ++j) {
				const uint64_t uid = uint64_t(flat[i + 3 + j * 2]);
				const int64_t spt = flat[i + 3 + j * 2 + 1];
				if (uid != 0 && spt > 0) {
					st.sp_map[uid] = spt;
				}
			}
			i += 3 + n * 2;
			continue;
		} else {
			break;
		}
		obs.push_back(o);
	}
	// (at one tick the reads come before the junction evidence: a read of an input ends a hold a row of the same tick
	// would make)
	std::stable_sort(obs.begin(), obs.end(), [](const Ob &a, const Ob &b) {
		if (a.tick != b.tick) {
			return a.tick < b.tick;
		}
		return (is_junction_obs(a.type) ? 1 : 0) < (is_junction_obs(b.type) ? 1 : 0);
	});
	using clk = std::chrono::steady_clock;
	auto us_since = [](clk::time_point a) { return int64_t(std::chrono::duration_cast<std::chrono::microseconds>(clk::now() - a).count()); };
	const clk::time_point t_start = clk::now();
	const int64_t orig = eng.tick();
	const int64_t target = std::max(orig, until);
	if (!obs.empty() && obs.front().tick < orig) {
		const int64_t to = std::max(obs.front().tick, orig - int64_t(eng.held()));
		eng.rw_cause = Engine::RW_OBS;
		if (to < orig && eng.rewind(int32_t(orig - to))) {
			st.rewinds++;
		}
	}
	st.us_rewind += us_since(t_start);
	static thread_local std::vector<PItem> E, all, rw_before;
	static thread_local std::vector<RItem> R;
	static thread_local std::unordered_map<uint64_t, int32_t> eidx, moved, lmap;
	static thread_local std::unordered_set<uint64_t> removed, rset, covered, own;
	static thread_local std::unordered_set<int64_t> seen_fronts;
	static thread_local std::unordered_set<int64_t> batch_read_keys;
	static thread_local std::unordered_map<int32_t, int32_t> cp_before_cnt, cp_after_cnt;
	static thread_local std::unordered_set<int32_t> cp_stolen_pi;
	static thread_local RwCoalBuf rw_coal;
	static thread_local std::vector<SnapItem> added;
	static thread_local std::vector<char> shift_blocks;
	E.clear();
	all.clear();
	R.clear();
	eidx.clear();
	removed.clear();
	added.clear();
	shift_blocks.clear();
	moved.clear();
	lmap.clear();
	rset.clear();
	seen_fronts.clear(); // sink lines' front pieces observed in this update
	batch_read_keys.clear();
	cp_before_cnt.clear();
	cp_after_cnt.clear();
	cp_stolen_pi.clear();
	rw_coal.clear();
	rw_before.clear();   // (rewrite log) the corrected line before the correction
	int64_t sink_first_events = 0;
	int32_t rw_line = -1;
	int32_t cp_line = -1;
	// (shift_keep) every item a read or wall of this update names: a shift leaves them to their own read
	covered.clear();
	own.clear();
	const bool check_ev_obs = !st.junc.empty() && st.hints && !st.compare_only && !obs.empty();
	const bool check_sink_obs = st.sink_first && !st.compare_only && !obs.empty();
	bool has_ev_obs = false;
	bool has_sink_obs = false;
	if (st.shift_keep || st.cross_piece_ask || check_ev_obs || check_sink_obs) {
		for (const Ob &o : obs) {
			if (st.cross_piece_ask && o.type == OBS_READ) {
				batch_read_keys.insert(o.piece);
			}
			if (st.shift_keep) {
				if (o.type == OBS_WALL) {
					covered.insert(uint64_t(flat[o.at]));
				} else if (o.type == OBS_READ) {
					for (int64_t q = 0; q < o.n; ++q) {
						covered.insert(uint64_t(flat[o.at + q * 4]));
					}
				}
			}
			if (check_ev_obs && !has_ev_obs) {
				if (is_junction_obs(o.type) || (o.type == OBS_READ && st.jrole.count(o.piece))) {
					has_ev_obs = true;
				}
			}
			if (check_sink_obs && !has_sink_obs && (o.type == OBS_READ || o.type == OBS_WALL)) {
				has_sink_obs = true;
			}
		}
	}
	// (M2) The junction evidence: hints, rows, `sh` and the reads of splitter pieces, looked at on their ticks without
	// writing, become fates and holds; the engine goes back to the oldest tick, they are put in (its replay moves what
	// the rules move), and the correcting pass below compares every read against that.
	static thread_local std::vector<uint8_t> ob_out;
	static thread_local std::vector<int32_t> ob_events;
	static thread_local std::vector<Dec> decs;
	ob_out.assign(obs.size(), OUT_SAME);
	ob_events.assign(obs.size(), 0);
	if (has_ev_obs) {
		const clk::time_point te = clk::now();
		const int64_t t_ev = eng.tick();
		decs.clear();
		static thread_local std::unordered_map<uint64_t, KeptWord> kept;
		kept.clear();
		st.kept_skip.clear();
		evidence(eng, st, obs, flat, decs, ob_out, kept);
		if (st.cross_kept) {
			merge_kept(eng, decs, kept, int64_t(eng.window()));
		}
		if (!decs.empty()) {
			if (eng.tick() > t_ev && eng.held() >= int32_t(eng.tick() - t_ev)) {
				eng.rw_cause = Engine::RW_EVIDENCE;
				eng.rewind(int32_t(eng.tick() - t_ev));
			}
			apply_decisions(eng, st, decs, ob_events);
		} else if (eng.tick() > t_ev) {
			int64_t min_pending = INT64_MAX;
			for (const Ob &o : obs) {
				if (!is_junction_obs(o.type) && o.tick >= t_ev && o.tick < min_pending) {
					min_pending = o.tick;
				}
			}
			if (min_pending < eng.tick()) {
				const int64_t back_to = std::max(t_ev, min_pending);
				if (eng.held() >= int32_t(eng.tick() - back_to)) {
					eng.rw_cause = Engine::RW_EVIDENCE;
					eng.rewind(int32_t(eng.tick() - back_to));
				}
			}
		}
		st.evidence_us += us_since(te);
	}
	// (sink_first) A draining loader's front observed first: its hold or let-go (back-dated into the engine's history)
	// decided before the update's other reads of the line are compared. Taken in tick order with them, a read of the
	// line's middle a tick before the front read that shows the stop was corrected against the engine's free-running
	// history, as a whole-line snapshot; the hold's rewind then replayed that stale snapshot over the held history, and
	// the items the engine had let go meanwhile were lost (the standing queue one item or more short).
	static thread_local std::vector<char> sink_done;
	sink_done.assign(obs.size(), 0);
	if (has_sink_obs) {
		const int64_t t0 = std::max(obs.front().tick, eng.tick());
		bool any = false;
		for (size_t q = 0; q < obs.size(); ++q) {
			const Ob &o = obs[q];
			if ((o.type != OBS_READ && o.type != OBS_WALL) || o.tick < eng.tick()) {
				continue;
			}
			const int32_t pi = eng.piece_index(o.piece);
			if (pi < 0 || eng.pieces[pi].line < 0) {
				continue;
			}
			const Line &L = eng.lines[eng.pieces[pi].line];
			if (L.end != END_SINK || L.pieces.front() != pi) {
				continue;
			}
			if (st.sink_first_held && L.sink_free) {
				continue; // (held lines only: a free line's front read in tick order with the rest)
			}
			const clk::time_point ts = clk::now();
			eng.step_to(o.tick);
			st.us_steps += us_since(ts);
			sink_first_events += sink_seen(eng, pi, o, flat, st);
			sink_done[q] = 1;
			any = true;
		}
		if (any && eng.tick() > t0) {
			eng.rw_cause = Engine::RW_SINK;
			eng.rewind(int32_t(eng.tick() - t0));
		}
	}
	// (--belt-v2-backdate-batch) a read's new-item back-date (only new: the engine's piece plus that one item) is tried
	// later, with the others of the update: when an observation of its line or of a line feeding it comes, when it
	// gets old for the rewind window, and at the update's end. All their puts in one rewind, compared on their reads'
	// ticks from the engine's history; those that don't fit swapped for the next try's puts in one rewind, and the
	// last ones for the read's own put on its tick (what the read's comparison would do: a port put) in one more.
	// Outcomes go out in the observations' order either way.
	struct NbCand {
		size_t oi;
		int32_t pi;
		int32_t li;
		int64_t t;
		int32_t d;
		size_t nr;
		int events;
		std::vector<RItem> R;
		std::vector<PItem> before; // (rewrite log) the line on the read's tick before its put
	};
	const bool nb_batch = st.new_backdate_batch && st.new_backdate > 0 && !st.compare_only && !st.new_backdate_any;
	static thread_local std::vector<NbCand> nb;
	static thread_local std::unordered_set<int32_t> nb_lines;
	static thread_local std::unordered_set<uint64_t> nb_uids;
	nb.clear();
	nb_lines.clear();
	nb_uids.clear();
	int64_t nb_t0 = INT64_MAX;
	static thread_local std::vector<int64_t> nb_out;
	nb_out.assign(nb_batch ? obs.size() * 5 : 0, 0);
	auto nb_emit = [&](size_t oi, int64_t type, int64_t piece, int64_t tick, int64_t outcome, int64_t events) {
		if (nb_batch) {
			int64_t *s = &nb_out[oi * 5];
			s[0] = type;
			s[1] = piece;
			s[2] = tick;
			s[3] = outcome;
			s[4] = events;
		} else {
			out.push_back(type);
			out.push_back(piece);
			out.push_back(tick);
			out.push_back(outcome);
			out.push_back(events);
		}
	};
	auto nb_flush = [&]() {
		if (nb.empty()) {
			return;
		}
		std::vector<char> done(nb.size(), 0);
		std::vector<Event> cur(nb.size()), rem, add, now;
		std::vector<char> live(nb.size(), 0), ok;
		std::vector<size_t> who;
		std::vector<Item> its;
		std::vector<int32_t> places;
		std::vector<Block> bl;
		const int64_t ks[3] = { st.new_backdate, st.new_backdate / 2, 0 };
		for (int stage = 0; stage < 3; ++stage) {
			rem.clear();
			add.clear();
			now.clear();
			who.clear();
			for (size_t c = 0; c < nb.size(); ++c) {
				if (done[c]) {
					continue;
				}
				if (live[c]) {
					rem.push_back(cur[c]);
					live[c] = 0;
				}
				const NbCand &C = nb[c];
				const RItem &r = C.R[C.nr];
				if (stage == 2) {
					// none fitted: the read's own put on its tick, after its step (apply_now there, as its comparison)
					now.push_back(ev_put(C.t, obs[C.oi].piece, r.pos, r.uid, r.kind, r.stack, r.spoil_tick));
					continue;
				}
				const Line &L = eng.lines[size_t(C.li)];
				const int64_t k = std::min<int64_t>(ks[stage], int64_t(L.length - 1 - C.d) / int64_t(L.speed));
				if (k < 1 || k >= int64_t(eng.held()) - (eng.tick() - C.t)) {
					continue;
				}
				const int32_t D = C.d + int32_t(k) * L.speed;
				const int32_t P = eng.piece_at(L, D);
				if (P < 0) {
					continue;
				}
				cur[c] = ev_put(C.t - k, eng.pieces[size_t(P)].key, D - eng.pieces[size_t(P)].off, r.uid, r.kind, r.stack, r.spoil_tick);
				cur[c].mode = PUT_RULE;
				st.new_backdate_tried++;
				add.push_back(cur[c]);
				who.push_back(c);
			}
			if (rem.empty() && add.empty() && now.empty()) {
				continue;
			}
			st.new_backdate_batches++;
			std::stable_sort(now.begin(), now.end(), [](const Event &a, const Event &b) { return a.tick < b.tick; });
			eng.replace_events(rem, add, ok, &now);
			for (size_t j = 0; j < add.size(); ++j) {
				const size_t c = who[j];
				if (!ok[j]) {
					continue;
				}
				live[c] = 1;
				const NbCand &C = nb[c];
				// the piece's items on the read's tick, from the line's history
				bool s2 = eng.line_at(C.li, C.t, its, places, bl);
				const int32_t lo = eng.pieces[size_t(C.pi)].off, hi = lo + eng.pieces[size_t(C.pi)].length;
				size_t q = 0;
				for (size_t m = 0; s2 && m < its.size(); ++m) {
					if (places[m] < lo || places[m] >= hi) {
						continue;
					}
					s2 = q < C.R.size() && its[m].uid == C.R[q].uid && its[m].kind == C.R[q].kind &&
							its[m].stack == C.R[q].stack && places[m] - lo == C.R[q].pos;
					q++;
				}
				s2 = s2 && q == C.R.size();
				if (s2) {
					done[c] = 1;
					live[c] = 0;
					st.new_backdated++;
				}
			}
		}
		for (size_t c = 0; c < nb.size(); ++c) {
			const NbCand &C = nb[c];
			if (st.rw_on && !done[c] && eng.line_at(C.li, C.t, its, places, bl)) {
				// the read's own put, as its comparison's port outcome logs it
				std::vector<PItem> after;
				for (size_t m = 0; m < its.size(); ++m) {
					after.push_back({its[m].uid, its[m].kind, its[m].stack, 0, places[m], 0});
				}
				log_rewrites(eng, C.li, C.before, C.t, OUT_PORT, st, &after, &rw_coal);
			}
			const int ev = C.events + 1;
			st.observed++;
			st.by_outcome[OUT_PORT]++;
			st.events += ev;
			nb_emit(C.oi, obs[C.oi].type, obs[C.oi].piece, C.t, OUT_PORT, ev);
		}
		nb.clear();
		nb_lines.clear();
		nb_uids.clear();
		nb_t0 = INT64_MAX;
	};
	static thread_local std::unordered_map<int64_t, std::unordered_set<uint64_t>> batch_r_uids_by_tick;
	bool batch_r_built = false;
	auto ensure_batch_r_uids = [&]() {
		if (batch_r_built) {
			return;
		}
		batch_r_built = true;
		batch_r_uids_by_tick.clear();
		for (const Ob &o : obs) {
			if (o.type == OBS_READ) {
				auto &s = batch_r_uids_by_tick[o.tick];
				for (int64_t q = 0; q < o.n; ++q) {
					const uint64_t u = uint64_t(flat[o.at + q * 4]);
					if (!provisional(u)) {
						s.insert(u);
					}
				}
			}
		}
	};
	for (size_t oi = 0; oi < obs.size(); ++oi) {
		const Ob &o = obs[oi];
		if (!nb.empty()) {
			const int32_t opi = eng.piece_index(o.piece);
			const int32_t oli = opi >= 0 ? eng.pieces[size_t(opi)].line : -1;
			// (its line, the line it hands over to, the lines feeding it; a read naming a pending item)
			bool flush = o.tick - nb_t0 >= int64_t(eng.held()) / 4 || (oli >= 0 && nb_lines.count(oli) > 0);
			if (!flush && (o.type == OBS_READ || o.type == OBS_WALL)) {
				const int64_t n = o.type == OBS_WALL ? 1 : o.n;
				for (int64_t q = 0; !flush && q < n; ++q) {
					flush = nb_uids.count(uint64_t(flat[o.at + q * (o.type == OBS_WALL ? 0 : 4)])) > 0;
				}
			}
			if (flush) {
				nb_flush();
			}
		}
		bool deferred = false;
		uint8_t outcome = OUT_SAME;
		int events = 0;
		const int32_t pi = eng.piece_index(o.piece);
		if (o.tick < eng.tick()) {
			outcome = OUT_STALE;
		} else if (is_junction_obs(o.type) || (has_ev_obs && !st.kept_skip.empty() &&
				std::find(st.kept_skip.begin(), st.kept_skip.end(), int32_t(oi)) != st.kept_skip.end())) {
			// (M2) a hint, row or `sh`: what the evidence pass made of it
			{
				const clk::time_point ts = clk::now();
				eng.step_to(o.tick);
				st.us_steps += us_since(ts);
			}
			outcome = ob_out[oi];
			events = ob_events[oi];
		} else if (pi < 0 || eng.pieces[pi].line < 0) {
			outcome = OUT_UNKNOWN;
		} else {
			{
				const clk::time_point ts = clk::now();
				eng.step_to(o.tick);
				st.us_steps += us_since(ts);
			}
			if (o.type == OBS_READ || o.type == OBS_WALL) {
				if (!sink_done[oi]) {
					events += quiet_redo_mid(eng, pi, o, flat, st);
					events += sink_mid_free(eng, pi, o, flat, st, seen_fronts);
					events += sink_seen(eng, pi, o, flat, st);
				}
				seen_fronts.insert(o.piece);
			}
			const int32_t li = eng.pieces[pi].line;
			const Line &L = eng.lines[li];
			const bool front_piece = L.pieces.front() == pi;
			const bool back_piece = L.pieces.back() == pi && L.feeders.empty();
			if (o.type == OBS_CHECK || o.type == OBS_CHECK_EX) {
				gather(eng, pi, E);
				const int64_t count = flat[o.at], front = flat[o.at + 1], back = flat[o.at + 2];
				const int64_t fu = flat[o.at + 3], bu = flat[o.at + 4];
				bool same = int64_t(E.size()) == count;
				if (same && !E.empty()) {
					// (an item the engine put for a filling loader stands for the game's until a read names it)
					same = E.front().pos == front && E.back().pos == back &&
							(fu == 0 || int64_t(E.front().uid) == fu || provisional(E.front().uid)) &&
							(bu == 0 || int64_t(E.back().uid) == bu || provisional(E.back().uid));
				}
				bool ex_hash_failed = false;
				if (o.type == OBS_CHECK_EX) {
					st.pf_checks++;
					if (same && !pf_check_matches(o.piece, o.tick, E, flat[o.at + 5], flat[o.at + 6], flat[o.at + 7],
							eng.det_cfg.ask_suppress_on())) {
						same = false;
						ex_hash_failed = (flat[o.at + 7] != 0);
						st.pf_differ++;
					}
				}
				if (!same && eng.det_cfg.ask_suppress_on() && int64_t(E.size()) == count && !E.empty()) {
					const int64_t df = front - E.front().pos;
					const int64_t db = back - E.back().pos;
					const bool uid_ok = (fu == 0 || int64_t(E.front().uid) == fu || provisional(E.front().uid)) &&
							(bu == 0 || int64_t(E.back().uid) == bu || provisional(E.back().uid));
					const int32_t stop_wall = (Engine::sink_wall_hold && L.end == END_SINK && !L.sink_free && L.sink_wall > 0)
							? L.sink_wall : 0;
					const bool at_stop_wall = st.wall_quiet > 0 && L.next_line != li &&
							!(L.end == END_SINK && L.sink_free) && !L.blocks.empty() &&
							L.blocks.front().place <= stop_wall;
					if (!ex_hash_failed && at_stop_wall && uid_ok && df >= 0 && df <= st.wall_quiet && db >= 0 && db <= st.wall_quiet) {
						bool pf_ok = true;
						if (o.type == OBS_CHECK_EX) {
							if (flat[o.at + 7] != 0) {
								pf_ok = false;
							} else {
								pf_ok = pf_check_matches(o.piece, o.tick, E, flat[o.at + 5], flat[o.at + 6], 0, false);
							}
						}
						if (pf_ok) {
							same = true;
							st.wall_quiet_skips++;
							st.asks_suppressed++;
						}
					} else if (!ex_hash_failed && st.packed_quiet > 0 && E.size() >= 2 && df == db && is_splitter_chain(eng, li)) {
						bool packed_homog = (back - front == (count - 1) * GAP);
						const int32_t k0 = E[0].kind;
						const int32_t s0 = E[0].stack;
						for (size_t q = 0; packed_homog && q < E.size(); ++q) {
							if (E[q].kind != k0 || E[q].stack != s0) {
								packed_homog = false;
							}
							if (q + 1 < E.size() && E[q + 1].pos - E[q].pos != GAP) {
								packed_homog = false;
							}
						}
						if (packed_homog) {
							int64_t rem_d = ((df % GAP) + GAP) % GAP;
							if (rem_d > GAP / 2) {
								rem_d -= GAP;
							}
							if (std::abs(rem_d) <= st.packed_quiet) {
								bool pf_ok = true;
								if (o.type == OBS_CHECK_EX) {
									if (flat[o.at + 7] != 0) {
										pf_ok = false;
									} else {
										pf_ok = pf_check_matches(o.piece, o.tick, E, flat[o.at + 5], flat[o.at + 6], 0, false);
									}
								}
								if (pf_ok) {
									same = true;
									st.packed_quiet_skips++;
									st.asks_suppressed++;
								}
							}
						}
					}
				}
				if (!same && !ex_hash_failed && eng.det_cfg.equiv_on() && int64_t(E.size()) == count && !E.empty() &&
						E.front().pos == front && E.back().pos == back) {
					bool eq_pf_ok = true;
					if (o.type == OBS_CHECK_EX) {
						if (flat[o.at + 7] != 0) {
							eq_pf_ok = false;
						} else {
							eq_pf_ok = pf_check_matches(o.piece, o.tick, E, flat[o.at + 5], flat[o.at + 6], 0, false);
						}
					}
					if (eq_pf_ok) {
						int32_t eq_si = -1;
						auto jr = st.jrole.find(o.piece);
						if (jr != st.jrole.end()) {
							const WireJunction &J = st.junc[size_t(jr->second.first)];
							eq_si = eng.side_index(J.unit, J.side);
						} else if (L.end == END_SPLIT && L.jn >= 0 && size_t(L.jn) < eng.sides.size()) {
							eq_si = L.jn;
						} else if (!L.pieces.empty()) {
							auto jr_back = st.jrole.find(eng.pieces[size_t(L.pieces.back())].key);
							if (jr_back != st.jrole.end()) {
								const WireJunction &J = st.junc[size_t(jr_back->second.first)];
								eq_si = eng.side_index(J.unit, J.side);
							}
						}
						if (eq_si >= 0 && size_t(eq_si) < eng.sides.size()) {
							SplitSide &S_eq = eng.sides[size_t(eq_si)];
							if (S_eq.pred.topo_gen == eng.topo_gen() && eng.check_visual_equivalence(S_eq)) {
								S_eq.pred.visually_equiv = true;
								S_eq.pred.checks_avoided++;
								S_eq.pred.record_diag(SDIAG_VIS_EQUIV, o.tick);
								same = true;
								st.asks_suppressed++;
							}
						}
					}
				}
				if (!same && eng.det_cfg.ask_suppress_on()) {
					uint8_t lvl = 5;
					if (int64_t(E.size()) == count && !E.empty() && count > 0) {
						bool meta_ok = true;
						if (st.pc_escalate) {
							const bool uid_ok = (fu == 0 || int64_t(E.front().uid) == fu || provisional(E.front().uid)) &&
									(bu == 0 || int64_t(E.back().uid) == bu || provisional(E.back().uid));
							const bool pf_ok = (o.type != OBS_CHECK_EX) ||
									(!ex_hash_failed && flat[o.at + 7] == 0 &&
									pf_check_matches(o.piece, o.tick, E, flat[o.at + 5], flat[o.at + 6], 0, false));
							meta_ok = !ex_hash_failed && uid_ok && pf_ok;
						}
						if (meta_ok) {
							if (E.front().pos == front && E.back().pos == back) {
								lvl = 2;
							} else if (std::abs(front - E.front().pos) <= GAP && std::abs(back - E.back().pos) <= GAP) {
								lvl = 3;
							}
						}
					}
					push_ask_leveled(st, o.piece, lvl);
				}
				outcome = same ? OUT_SAME : OUT_DIFFER;
			} else if (o.type == OBS_HRUN) {
				GroupDef g;
				g.gid = o.piece;
				g.keys.assign(flat + o.at + 7, flat + o.at + 7 + o.n);
				const uint8_t state_stack = uint8_t(flat[o.at]);
				const int32_t kind = int32_t(flat[o.at + 1]);
				const int64_t total_n = flat[o.at + 2];
				const uint64_t front_uid = uint64_t(flat[o.at + 3]);
				const int32_t front_pos = int32_t(flat[o.at + 4]);
				const int32_t back_pos = int32_t(flat[o.at + 5]);
				outcome = eng.verify_hrun(g, o.tick, state_stack, kind, total_n, front_uid, front_pos, back_pos)
						? OUT_SAME : OUT_DIFFER;
			} else if (o.type == OBS_WALL && st.compare_only) {
				outcome = OUT_SAME;
			} else if (o.type == OBS_WALL) {
				const uint64_t uid = uint64_t(flat[o.at]);
				const int32_t target_place = eng.pieces[pi].off + int32_t(flat[o.at + 1]);
				line_all(eng, L, all);
				if (st.rw_on) {
					rw_before = all;
					rw_line = li;
				}
				int32_t j = -1;
				for (size_t q = 0; q < all.size(); ++q) {
					if (all[q].uid == uid) {
						j = int32_t(q);
						break;
					}
				}
				if (j < 0) {
					outcome = OUT_UNKNOWN;
				} else if (j == 0 && all[0].place == target_place) {
					outcome = OUT_SAME;
				} else if ((st.bus_fix & BUS_WALL_RENAME) && j >= WALL_RENAME_MIN && L.next_line != li &&
						std::abs(all[0].place - target_place) <= WALL_RENAME_NEAR && all[0].kind == all[size_t(j)].kind &&
						all[0].stack == all[size_t(j)].stack &&
						JunctionCalls::relabel(eng, o.tick, o.piece, all[0].uid, uid)) {
					st.wall_renames++;
					events++;
					outcome = OUT_RELABEL;
				} else {
					const int64_t raw_d = int64_t(target_place) - int64_t(all[size_t(j)].place);
					const int32_t d = (st.ring_wrap && L.next_line == li && L.length > 0)
							? ring_shortest_delta(raw_d, L.length)
							: int32_t(raw_d);
					if (d == 0) {
						for (int32_t q = 0; q < j; ++q) {
							eng.apply_now(ev_take(o.tick, all[size_t(q)].uid, o.piece));
							events++;
						}
						outcome = OUT_PORT;
					} else {
						removed.clear();
						added.clear();
						for (int32_t q = 0; q < j; ++q) {
							removed.insert(all[size_t(q)].uid);
						}
						shift_blocks.assign(L.blocks.size(), 0);
						shift_blocks[size_t(all[size_t(j)].block)] = 1;
						if (j == 0 && wall_quiet_at_stop(L, li, st.wall_quiet, d, shift_blocks)) {
							st.wall_quiet_skips++;
							outcome = OUT_SAME;
						} else {
							moved.clear();
							own.clear();
							own.insert(uid);
							const int32_t plo = eng.pieces[pi].off, phi = plo + eng.pieces[pi].length;
							if (st.shift_tail && L.next_line == li) {
								bool wraps_ring = false;
								if (st.ring_wrap && L.length > 0 && st.ring_shift == 0) {
									for (const PItem &p : all) {
										if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
											const int64_t np = int64_t(p.place) + int64_t(d);
											if (np < 0 || np >= L.length) {
												wraps_ring = true;
												break;
											}
										}
									}
								}
								if (wraps_ring) {
									for (const PItem &p : all) {
										if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
											moved[p.uid] = p.place + d;
										}
									}
									shift_blocks.clear();
								} else {
									shift_tail(eng, L, shift_blocks, d, all[size_t(j)].place, moved);
									if (st.ring_shift == 1) {
										shift_run(eng, L, d, all[size_t(j)].place, all[size_t(j)].place, moved, st,
												st.ring_wrap ? L.length : 0);
									} else if (st.ring_shift == 2) {
										ring_own(eng, L, all[size_t(j)].place, all[size_t(j)].place, moved, st);
									}
								}
								events += compose(eng, li, shift_blocks, 0, removed, added, &moved, false, st.hidden_gap, st.ring_wrap);
							} else if (st.shift_keep && L.next_line != li &&
									shift_span(eng, L, shift_blocks, d, all[size_t(j)].place, all[size_t(j)].place, covered, own, moved,
											(st.bus_fix & BUS_NO_STACK) != 0, &st.no_stack_drops,
											st.shift_no_overlap ? plo : -1, st.shift_no_overlap ? phi : -1)) {
								st.shift_kept++;
								events += compose(eng, li, shift_blocks, 0, removed, added, &moved, false, st.hidden_gap, st.ring_wrap);
							} else {
								events += compose(eng, li, shift_blocks, d, removed, added, nullptr, false, st.hidden_gap, st.ring_wrap);
							}
							outcome = OUT_SHIFT;
						}
					}
				}
				if (j >= 0 && st.ew_budget && !st.edge_owns(o.piece, eng.tick()) &&
						eng.lines[size_t(li)].end == END_SINK && !eng.lines[size_t(li)].pieces.empty() &&
						eng.lines[size_t(li)].pieces.front() == pi && eng.pieces[size_t(pi)].shape != SHAPE_LOADER &&
						eng.lines[size_t(li)].sink_free && eng.lines[size_t(li)].sink_budget > 0) {
					Event be;
					be.tick = o.tick;
					be.kind = EV_SINK;
					be.mode = 2;
					be.amount = 0;
					be.flags = EVF_WIRE;
					be.piece = o.piece;
					eng.apply_now(be);
					events++;
				}
			} else {
				if (!st.compare_only && eng.pieces[size_t(pi)].unread_ext) {
					Event ce;
					ce.tick = o.tick;
					ce.kind = EV_EXT_CLEAR;
					ce.flags = EVF_WIRE;
					ce.piece = o.piece;
					eng.apply_now(ce);
				}
				gather(eng, pi, E);
				R.clear();
				for (int64_t q = 0; q < o.n; ++q) {
					const int64_t *r = flat + o.at + q * 4;
					const uint64_t uid = uint64_t(r[0]);
					int64_t spt = 0;
					if (!st.sp_map.empty()) {
						auto sit = st.sp_map.find(uid);
						if (sit != st.sp_map.end()) {
							spt = sit->second;
						}
					}
					R.push_back({uid, int32_t(r[1]), int32_t(r[2]), int32_t(r[3]), spt});
				}
				std::stable_sort(R.begin(), R.end(), [](const RItem &a, const RItem &b) { return a.pos < b.pos; });
				if (!st.compare_only && Engine::sink_ext_hold && L.end == END_SINK && !L.sink_free && !R.empty() &&
						R[0].pos > 0 && R[0].pos < GAP && L.pieces.size() >= 2) {
					for (size_t j = 1; j < L.pieces.size(); ++j) {
						if (L.pieces[j] == pi) {
							const Piece &Prev = eng.pieces[size_t(L.pieces[j - 1])];
							if (Prev.unread_ext && Prev.ext_wall < R[0].pos) {
								Event we;
								we.tick = o.tick;
								we.kind = EV_EXT_CLEAR;
								we.mode = 1;
								we.pos = R[0].pos;
								we.flags = EVF_WIRE;
								we.piece = Prev.key;
								eng.apply_now(we);
							}
							break;
						}
					}
				}
				bool same = E.size() == R.size();
				for (size_t q = 0; same && q < E.size(); ++q) {
					same = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack && E[q].pos == R[q].pos;
				}
				if (!st.compare_only) {
					// (fill_loaders) a filling loader's puts the engine made take the game's ids where the read has an
					// item the line hasn't at the same place, kind and stack: renamed in place (nothing moves, nothing is
					// a correction); whatever else differs is compared as before
					bool any_prov = false;
					for (const PItem &e : E) {
						any_prov = any_prov || provisional(e.uid);
					}
					bool renamed = false;
					if (any_prov) {
						std::vector<char> used(E.size(), 0);
						for (const RItem &r : R) {
							if (provisional(r.uid) || line_has(eng, li, r.uid)) {
								continue;
							}
							for (size_t q = 0; q < E.size(); ++q) {
								if (!used[q] && provisional(E[q].uid) && E[q].pos == r.pos && E[q].kind == r.kind &&
										E[q].stack == r.stack) {
									used[q] = 1;
									Event e;
									e.tick = o.tick;
									e.kind = EV_RENAME;
									e.piece = o.piece;
									e.uids = { E[q].uid, r.uid };
									eng.apply_now(e);
									st.renamed++;
									renamed = true;
									break;
								}
							}
						}
					}
					if (renamed) {
						gather(eng, pi, E);
						same = E.size() == R.size();
						for (size_t q = 0; same && q < E.size(); ++q) {
							same = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack &&
									E[q].pos == R[q].pos;
						}
					}
				}
				// (M2, --belt-v2-relabel) Places, kinds and stacks first (D2): where they run alike and the places differ by
				// one amount at most, other ids are only names: the engine's items take the read's ids and nothing moves (a
				// different amount of places is then a shift found by id, as before)
				bool relabeled = false;
				// (not on a line a loader drains: what it took leaves ids shifting down its queue, and the take is the event.
				// edge_names: a lane that only leads out of the sent square is a belt like any other, where every place is the read's;
				// but let run free, names further back say that the game's stands: that is told by the shift below)
				const bool edge_lane = st.edge_names && L.end == END_SINK && !L.pieces.empty() && !(L.sink_free && L.sink_budget < 0) &&
						eng.pieces[size_t(L.pieces.front())].shape != SHAPE_LOADER;
				if (!same && !st.compare_only && st.relabel && (L.end != END_SINK || edge_lane) && !E.empty() && E.size() == R.size()) {
					bool alike = true, uniform = !edge_lane || R[0].pos == E[0].pos;
					for (size_t q = 0; q < E.size() && alike; ++q) {
						alike = E[q].kind == R[q].kind && E[q].stack == R[q].stack;
						uniform = uniform && R[q].pos - E[q].pos == R[0].pos - E[0].pos;
					}
					if (alike && uniform && R[0].pos != E[0].pos) {
						for (size_t q = 0; q < R.size() && uniform; ++q) {
							if (provisional(R[q].uid)) {
								continue;
							}
							for (size_t j = 0; j < E.size(); ++j) {
								if (j != q && E[j].uid == R[q].uid) {
									uniform = false;
									break;
								}
							}
						}
					}
					if (alike && uniform) {
						bool batch_swap_ok = edge_lane || ((st.bus_fix & BUS_LINE_RELABEL) != 0 && R[0].pos == E[0].pos);
						if (!batch_swap_ok && R[0].pos == E[0].pos) {
							ensure_batch_r_uids();
							auto bit = batch_r_uids_by_tick.find(o.tick);
							if (bit != batch_r_uids_by_tick.end() && !bit->second.empty()) {
								bool all_in_batch = true;
								for (size_t q = 0; q < E.size(); ++q) {
									if (E[q].uid != R[q].uid && !bit->second.count(E[q].uid)) {
										all_in_batch = false;
										break;
									}
								}
								batch_swap_ok = all_in_batch;
							}
						}
						const int n = relabel_piece(eng, st, li, E, R, o.tick, o.piece, batch_swap_ok);
						if (n > 0) {
							relabeled = true;
							events += n;
							if (st.rw_on) {
								st.rw.push_back(o.tick);
								st.rw.push_back(o.piece);
								st.rw.push_back(RW_RELABEL);
								st.rw.push_back(1);
								st.rw.push_back(0);
								st.rw.push_back(0);
							}
							gather(eng, pi, E);
							same = E.size() == R.size();
							for (size_t q = 0; same && q < E.size(); ++q) {
								same = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack &&
										E[q].pos == R[q].pos;
							}
						}
					}
				}
				// (BUS_REKIND_SHIFT) the read's items at the engine's places, its ids the engine's k items further back on
				// this line in order: the line's ids are k behind the game's (a packed line that missed its trickle steps,
				// places right). Every item takes the id, kind and stack of the item k behind it (one rebuild, nothing moves):
				// the front k ids have gone on past the line's end, the back k items take provisional ids a read names later.
				bool behind = false;
				// (BUS_READ_SLIP) both the game's belt and the engine's packed, every item the same less than a gap apart: the
				// picture is right, so where names are a place or more off only the names change; going by them would move items
				// and open a hole. slip: how far apart (0: not such a read). slip_line: the names may be late on the whole line;
				// 0 when a read of the same tick further ahead has its names right (items were really taken in between, or came).
				int32_t slip = 0, slip_line = 0;
				if (!same && (st.bus_fix & BUS_READ_SLIP) && E.size() == R.size() && R.size() >= 2 && L.end != END_SINK) {
					const int32_t d = R[0].pos - E[0].pos;
					bool packed = d != 0 && std::abs(d) < GAP;
					for (size_t q = 0; packed && q < E.size(); ++q) {
						packed = R[q].pos == E[q].pos + d && (q == 0 || E[q].pos == E[q - 1].pos + GAP);
					}
					if (packed) {
						std::vector<PItem> la;
						line_all(eng, L, la);
						const int32_t off = eng.pieces[size_t(pi)].off;
						for (const PItem &p : la) {
							for (const RItem &r : R) {
								if (p.uid == r.uid && std::abs(p.place - off - r.pos) >= GAP) {
									slip = d;
								}
							}
						}
						slip_line = slip;
						for (size_t oj = 0; slip_line != 0 && oj < obs.size(); ++oj) {
							const Ob &o2 = obs[oj];
							if (o2.type != OBS_READ || o2.tick != o.tick || o2.piece == o.piece || o2.n < 1) {
								continue;
							}
							for (int32_t pj : L.pieces) {
								if (pj == pi) {
									break;
								}
								if (eng.pieces[size_t(pj)].key != o2.piece) {
									continue;
								}
								const int32_t place = eng.pieces[size_t(pj)].off + int32_t(flat[o2.at + 2]);
								for (const PItem &p : la) {
									if (p.uid == uint64_t(flat[o2.at]) && std::abs(p.place - place) < GAP) {
										slip_line = 0;
									}
								}
							}
						}
						st.read_slips += slip != 0;
					}
				}
				const bool best = (st.bus_fix & BUS_REKIND_BEST) != 0;
				if (!same && !st.compare_only && (st.bus_fix & BUS_REKIND_SHIFT) && !R.empty() && (best || E.size() == R.size()) &&
						L.end != END_SINK) {
					std::vector<PItem> la;
					line_all(eng, L, la);
					std::unordered_map<uint64_t, int32_t> idx;
					for (size_t q = 0; q < la.size(); ++q) {
						idx[la[q].uid] = int32_t(q);
					}
					int32_t k = 0;
					bool have_k = false, ok = false;
					if (!best) {
						// (k from the read's ids the line has, at least half of them, all agreeing; the rest new to the line)
						auto e0 = idx.find(E[0].uid);
						ok = e0 != idx.end();
						size_t found = 0;
						for (size_t q = 0; ok && q < R.size(); ++q) {
							ok = E[q].pos + slip_line == R[q].pos && !provisional(R[q].uid);
							auto f = idx.find(R[q].uid);
							if (!ok || f == idx.end()) {
								continue;
							}
							const int32_t k1 = f->second - e0->second - int32_t(q);
							if (!have_k) {
								k = k1;
								have_k = true;
							}
							ok = k1 == k;
							found++;
						}
						ok = ok && have_k && found * 2 >= R.size();
					} else {
						// (BUS_REKIND_BEST) each read item against the engine's item at its place on the piece (if any): the
						// offset most of them give, at least two and half the read's items
						std::unordered_map<int32_t, int32_t> at_pos;
						for (const PItem &e : E) {
							at_pos[e.pos] = idx.count(e.uid) ? idx[e.uid] : -1;
						}
						std::unordered_map<int32_t, int32_t> votes;
						for (const RItem &r : R) {
							auto ep = at_pos.find(r.pos);
							auto f = idx.find(r.uid);
							if (ep == at_pos.end() || ep->second < 0 || f == idx.end() || provisional(r.uid)) {
								continue;
							}
							votes[f->second - ep->second]++;
						}
						int32_t nb = 0;
						for (const auto &v : votes) {
							if (v.first != 0 && (v.second > nb || (v.second == nb && std::abs(v.first) < std::abs(k)))) {
								nb = v.second;
								k = v.first;
							}
						}
						have_k = nb > 0;
						ok = nb >= 2 && size_t(nb) * 2 >= R.size() && (votes.count(0) == 0 || votes[0] < nb);
						ok ? st.rekind_best++ : (have_k ? st.rekind_best_weak++ : st.rekind_best_none++);
					}
					ok = ok && have_k && (k > 0 || (k < 0 && (st.bus_fix & BUS_REKIND_AHEAD)));
					if (ok && k > 0 && L.end == END_SPLIT && !L.pieces.empty()) {
						auto jrit = st.jrole.find(eng.pieces[size_t(L.pieces.front())].key);
						if (jrit != st.jrole.end() && jrit->second.second <= 1 &&
								st.open_holds.count(int64_t(jrit->second.first) * 2 + jrit->second.second)) {
							ok = false;
						}
					}
					if (ok) {
						behind = true;
						Event ev;
						ev.tick = eng.tick();
						ev.kind = EV_REBUILD;
						ev.flags = EVF_WIRE;
						ev.piece = eng.pieces[L.pieces.front()].key;
						for (size_t q = 0; q < la.size(); ++q) {
							const PItem &p = la[q];
							const int32_t ppi = eng.piece_at(L, p.place);
							if (ppi < 0) {
								continue;
							}
							SnapItem sn;
							sn.piece = eng.pieces[ppi].key;
							sn.pos = p.place - eng.pieces[ppi].off;
							const int64_t src = int64_t(q) + k;
							if (src >= 0 && src < int64_t(la.size())) {
								const PItem &b = la[size_t(src)];
								sn.uid = b.uid;
								sn.kind = b.kind;
								sn.stack = b.stack;
								sn.spoil_tick = b.spoil_tick;
								if (!provisional(b.uid)) {
									sn.put_tick = b.put_tick;
									sn.from_line = b.from_line;
								}
								for (const RItem &ri : R) {
									if (ri.uid == b.uid) {
										sn.flags = SNAP_OBSERVED;
										break;
									}
								}
							} else {
								sn.uid = temp_uid();
								sn.kind = p.kind;
								sn.stack = p.stack;
								sn.spoil_tick = p.spoil_tick;
							}
							ev.snap.push_back(sn);
						}
						eng.apply_now(ev);
						st.rekind_shifts++;
						st.rekind_shift_items += k;
						if (k < 0) {
							st.rekind_ahead_n++;
						}
						events++;
						relabeled = true;
						gather(eng, pi, E);
						same = E.size() == R.size();
						for (size_t q = 0; same && q < E.size(); ++q) {
							same = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack &&
									E[q].pos == R[q].pos;
						}
					}
				}
				// (BUS_READ_REKIND) every place the engine's: other ids or kinds are only names, given in place atomically.
				if (!same && !st.compare_only && (st.bus_fix & BUS_READ_REKIND) && L.end != END_SINK && !E.empty() &&
						E.size() == R.size()) {
					bool places = true;
					std::unordered_set<uint64_t> seen_r;
					seen_r.reserve(R.size());
					for (size_t q = 0; q < E.size() && places; ++q) {
						places = E[q].pos + slip == R[q].pos && !provisional(R[q].uid) && R[q].uid != 0 &&
								seen_r.insert(R[q].uid).second;
					}
					if (places) {
						Event e;
						e.tick = o.tick;
						e.kind = EV_NAMED;
						e.flags = EVF_WIRE;
						e.piece = o.piece;
						e.mode = 2;
						for (size_t q = 0; q < E.size(); ++q) {
							if (E[q].uid != R[q].uid || E[q].kind != R[q].kind || E[q].stack != R[q].stack) {
								e.uids.push_back(E[q].uid);
								SnapItem s;
								s.piece = o.piece;
								s.pos = R[q].pos - slip;
								s.uid = R[q].uid;
								s.kind = R[q].kind;
								s.stack = R[q].stack;
								e.snap.push_back(s);
							}
						}
						const int n = int(e.uids.size());
						if (n > 0) {
							eng.apply_now(e);
						}
						gather(eng, pi, E);
						same = E.size() == R.size();
						for (size_t q = 0; same && q < E.size(); ++q) {
							same = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack &&
									E[q].pos == R[q].pos;
						}
						st.rekinded += n;
						st.rekind_reads++;
						relabeled = relabeled || n > 0;
						events += n;
					}
				}
				bool backdated = false;
				if (!same && !st.compare_only && st.put_backdate && L.speed > 0 && !st.put_spots.empty()) {
					auto sp = st.put_spots.find(o.piece);
					const RItem *nr = nullptr;
					int nn = 0;
					if (sp != st.put_spots.end()) {
						for (const RItem &r : R) {
							if (!provisional(r.uid) && !line_has(eng, li, r.uid)) {
								nn++;
								nr = &r;
							}
						}
					}
					int32_t S = -1;
					if (nn == 1) {
						for (int32_t s : sp->second) {
							if (s >= nr->pos && (S < 0 || s < S)) {
								S = s;
							}
						}
					}
					const int64_t k = S >= 0 ? int64_t(S - nr->pos) / int64_t(L.speed) : 0;
					if (S >= 0 && k >= 1 && k < int64_t(eng.held())) {
						Event e = ev_put(o.tick - k, o.piece, S, nr->uid, nr->kind, nr->stack, nr->spoil_tick);
						e.mode = PUT_RULE;
						st.puts_backdate_tried++;
						if (eng.add_event_in(e, li)) {
							gather(eng, pi, E);
							bool s2 = E.size() == R.size();
							for (size_t q = 0; s2 && q < E.size(); ++q) {
								s2 = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack &&
										E[q].pos == R[q].pos;
							}
							if (s2) {
								backdated = true;
								st.puts_backdated++;
								events++;
							} else {
								eng.remove_event_in(e, li);
								gather(eng, pi, E);
							}
						}
					}
				}
				if (!same && !backdated && !st.compare_only && st.new_backdate > 0 && L.speed > 0) {
					// (--belt-v2-new-backdate=<ticks>) one item new to the line in a read with no drop place known (a
					// drill's put the client wasn't told of, a lane the bridge seldom reads): put where it would have been
					// that many ticks before (the line's speed upstream, half that if it doesn't fit), kept only when the
					// read is then the engine's, so it is drawn from then on, not first at its read's tick
					const RItem *nr = nullptr;
					int nn = 0;
					for (const RItem &r : R) {
						if (provisional(r.uid)) {
							continue;
						}
						if (st.new_backdate_any ? !line_has(eng, li, r.uid) : !eng.uid_known(r.uid)) {
							nn++;
							nr = &r;
						}
					}
					if (nn == 1 && !st.new_backdate_any) {
						// (only new) and only when the read is the engine's piece plus that one item: anything else the
						// back-dated put can't make the same, and each try rewinds the engine
						bool plus_one = E.size() + 1 == R.size();
						for (size_t q = 0, w = 0; plus_one && q < R.size(); ++q) {
							if (&R[q] == nr) {
								continue;
							}
							plus_one = E[w].uid == R[q].uid && E[w].kind == R[q].kind && E[w].stack == R[q].stack &&
									E[w].pos == R[q].pos;
							w++;
						}
						if (!plus_one) {
							nn = 0;
						}
					}
					if (nn == 1 && nb_batch && find_near_j(eng, st, li, nr->uid) < 0) {
						// (later, with the update's others; only when a miss is the read's own port put: the item on
						// no line near this one)
						nb.push_back({oi, pi, li, o.tick, eng.pieces[size_t(pi)].off + nr->pos, size_t(nr - R.data()), events, R, {}});
						if (st.rw_on) {
							line_all(eng, L, nb.back().before);
						}
						nb_lines.insert(li);
						if (L.next_line >= 0) {
							nb_lines.insert(L.next_line);
						}
						for (int32_t f : L.feeders) {
							nb_lines.insert(f);
						}
						nb_uids.insert(nr->uid);
						nb_t0 = std::min(nb_t0, o.tick);
						deferred = true;
					} else if (nn == 1) {
						const int32_t d = eng.pieces[size_t(pi)].off + nr->pos;
						const int64_t ks[2] = { st.new_backdate, st.new_backdate / 2 };
						for (int64_t k0 : ks) {
							int64_t k = std::min<int64_t>(k0, int64_t(L.length - 1 - d) / int64_t(L.speed));
							if (k < 1 || k >= int64_t(eng.held())) {
								continue;
							}
							const int32_t D = d + int32_t(k) * L.speed;
							const int32_t P = eng.piece_at(L, D);
							if (P < 0) {
								continue;
							}
							Event e = ev_put(o.tick - k, eng.pieces[size_t(P)].key, D - eng.pieces[size_t(P)].off, nr->uid, nr->kind, nr->stack, nr->spoil_tick);
							// Explicit "any" may backdate an observed transfer: move only from the observed owner.
							const int32_t owner = st.new_backdate_any ? eng.find_uid(nr->uid) : -1;
							if (owner >= 0) {
								const Line &src = eng.lines[size_t(owner)];
								if (src.pieces.empty() || owner == li) {
									continue;
								}
								e.mode = PUT_WIRE;
								e.source_piece = eng.pieces[size_t(src.pieces.front())].key;
							} else {
								e.mode = PUT_RULE;
							}
							st.new_backdate_tried++;
							if (!(owner >= 0 ? eng.add_event(e) : eng.add_event_in(e, li))) {
								continue;
							}
							gather(eng, pi, E);
							bool s2 = E.size() == R.size();
							for (size_t q = 0; s2 && q < E.size(); ++q) {
								s2 = E[q].uid == R[q].uid && E[q].kind == R[q].kind && E[q].stack == R[q].stack &&
										E[q].pos == R[q].pos;
							}
							if (s2) {
								backdated = true;
								st.new_backdated++;
								events++;
								break;
							}
							if (owner >= 0) {
								eng.remove_event(e);
							} else {
								eng.remove_event_in(e, li);
							}
							gather(eng, pi, E);
						}
					}
				}
				if (deferred) {
					// (backdate batch) decided after the tick's other observations
				} else if (st.compare_only) {
					outcome = same ? OUT_SAME : OUT_WHOLE;
				} else if (backdated) {
					outcome = OUT_PORT;
				} else if (same) {
					outcome = relabeled ? OUT_RELABEL : OUT_SAME;
				} else {
					// The read's items found anywhere on the line give its offset from the engine (in line places): one
					// offset for all is the engine right (0) or one block off (a shift); items new to the line and items
					// gone from the piece are port events.
					line_all(eng, L, all);
					if (st.rw_on) {
						rw_before = all;
						rw_line = li;
					}
					lmap.clear();
					for (size_t q = 0; q < all.size(); ++q) {
						lmap[all[q].uid] = int32_t(q);
					}
					rset.clear();
					for (const RItem &r : R) {
						rset.insert(r.uid);
					}
					if (st.cross_piece_ask && !st.compare_only) {
						cp_line = li;
						cp_before_cnt.clear();
						cp_stolen_pi.clear();
						for (const PItem &p : all) {
							const int32_t qpi = eng.piece_at(L, p.place);
							if (qpi >= 0) {
								cp_before_cnt[qpi]++;
								if (qpi != pi && rset.count(p.uid)) {
									cp_stolen_pi.insert(qpi);
								}
							}
						}
					}
					const int32_t lo = eng.pieces[pi].off, hi = lo + eng.pieces[pi].length;
					bool kinds_ok = true, one_delta = true, have_d = false;
					int32_t d = 0;
					int32_t c_lo = INT32_MAX, c_hi_r = INT32_MIN, c_hi_e = INT32_MIN;
					std::vector<int32_t> dds, xs, ms;
					shift_blocks.assign(L.blocks.size(), 0);
					for (size_t q = 0; q < R.size(); ++q) {
						auto it = lmap.find(R[q].uid);
						if (it == lmap.end()) {
							xs.push_back(int32_t(q));
							continue;
						}
						const PItem &e = all[size_t(it->second)];
						if (e.kind != R[q].kind || e.stack != R[q].stack) {
							kinds_ok = false;
						}
						const int64_t raw_dd = int64_t(lo) + int64_t(R[q].pos) - int64_t(e.place);
						const int32_t dd = (st.ring_wrap && L.next_line == li && L.length > 0)
								? ring_shortest_delta(raw_dd, L.length)
								: int32_t(raw_dd);
						dds.push_back(dd);
						if (!have_d) {
							d = dd;
							have_d = true;
						} else if (dd != d) {
							one_delta = false;
						}
						shift_blocks[size_t(e.block)] = 1;
						c_lo = std::min(c_lo, e.place);
						c_hi_e = std::max(c_hi_e, e.place);
						c_hi_r = std::max(c_hi_r, lo + R[q].pos);
					}
					// the line's hindmost item: a read's item behind it on a line no other line feeds came in at the back
					const int32_t hind = L.blocks.empty() ? -1 : L.blocks.back().place + L.blocks.back().extent;
					const bool fed_back = L.feeders.empty();
					int32_t interior = 0;
					for (int32_t q : xs) {
						const int32_t rp = lo + R[size_t(q)].pos;
						const bool at_back = (fed_back && rp > hind) || (back_piece && (!have_d || rp > c_hi_r));
						interior += at_back ? 0 : 1;
					}
					for (size_t q = 0; q < E.size(); ++q) {
						const PItem &e = E[q];
						if (rset.count(e.uid)) {
							continue;
						}
						int32_t np = e.place + (have_d && one_delta && shift_blocks[size_t(e.block)] ? d : 0);
						if (st.ring_wrap && L.next_line == li && L.length > 0) {
							np = ring_mod(np, L.length);
						}
						if (np < lo || np >= hi) {
							continue; // moved off the piece with its block
						}
						ms.push_back(int32_t(q));
						const bool at_front = front_piece && (!have_d || e.place < c_lo);
						interior += at_front ? 0 : 1;
					}
					const bool small = interior <= PORT_MAX;
					const bool overcap_hidden_read = st.hidden_gap && eng.pieces[size_t(pi)].shape == SHAPE_HIDDEN &&
							int32_t(R.size()) > (hi - lo + GAP - 1) / GAP && !xs.empty();
					if (kinds_ok && one_delta && small && (!have_d || d == 0) && !overcap_hidden_read) {
						// PORT: atomic PUT_RETURN preflight for returnable splitter items; take blocked ones locally.
						std::vector<Event> returns;
						for (int32_t q : ms) {
							const PItem &e = E[size_t(q)];
							int64_t back_piece_key = -1;
							auto jr = st.jrole.find(o.piece);
							if (jr != st.jrole.end() && jr->second.second >= 2 && st.hints) {
								bool matched_by_place = false;
								if (st.absent_by_place) {
									for (const RItem &r : R) {
										if (r.kind == e.kind && r.stack == e.stack && std::abs(r.pos - e.pos) < GAP / 2) {
											matched_by_place = true;
											break;
										}
									}
								}
								Loc where;
								const int64_t max_age = std::max<int64_t>(eng.held(), eng.window());
								if (!matched_by_place && find_in_line(eng, li, e.uid, where) && where.put_tick >= 0 &&
										where.put_tick <= o.tick && o.tick - where.put_tick <= max_age) {
									const WireJunction &J = st.junc[size_t(jr->second.first)];
									const SideLines sl = side_lines(eng, J);
									if (where.from_line >= 0) {
										if (sl.in[0] == where.from_line) {
											back_piece_key = J.in_key[0];
										} else if (sl.in[1] == where.from_line) {
											back_piece_key = J.in_key[1];
										}
									} else if (o.tick - where.put_tick < int64_t(eng.held())) {
										for (int h = 0; h < 2 && back_piece_key < 0; ++h) {
											std::vector<Item> its;
											std::vector<int32_t> places;
											std::vector<Block> bl;
											if (sl.in[h] >= 0 && where.put_tick - 1 >= eng.tick() - int64_t(eng.held()) &&
													eng.line_at(sl.in[h], where.put_tick - 1, its, places, bl) && !its.empty() &&
													its.front().uid == e.uid) {
												back_piece_key = J.in_key[h];
											}
										}
									}
								}
							}
							if (back_piece_key >= 0) {
								Event ret = ev_put(o.tick, back_piece_key, 0, e.uid, e.kind, e.stack, e.spoil_tick);
								ret.mode = PUT_RETURN;
								ret.require_space = (st.bus_fix & BUS_NO_STACK) != 0;
								ret.source_piece = o.piece;
								ret.amount = int32_t(o.tick - e.put_tick);
								const bool reserved = std::any_of(returns.begin(), returns.end(),
										[&](const Event &other) { return other.piece == back_piece_key; });
								if (!Engine::return_preflight) {
									ret.mode = PUT_PLAIN;
									ret.source_piece = -1;
									returns.push_back(ret);
									continue;
								}
								if (!(ret.require_space && reserved) && eng.can_return(ret)) {
									returns.push_back(ret);
									continue;
								}
								if (ret.require_space) {
									st.no_stack_drops++;
								}
								st.sendbacks_refused++;
							}
							eng.apply_now(ev_take(o.tick, e.uid, o.piece));
							events++;
						}
						for (const Event &ret : returns) {
							eng.apply_now(ret);
							st.teleports++;
							events++;
						}
						for (int32_t q : xs) {
							const RItem &r = R[size_t(q)];
							const int32_t at = find_near_j(eng, st, li, r.uid);
							Event put = ev_put(o.tick, o.piece, r.pos, r.uid, r.kind, r.stack, r.spoil_tick);
							if (at >= 0) {
								if (at != li) {
									put.mode = PUT_WIRE;
									put.source_piece = eng.pieces[eng.lines[size_t(at)].pieces.front()].key;
									if (!st.junc.empty()) {
										st.teleports++;
									}
								}
							}
							eng.apply_now(put);
							events++;
						}
						outcome = OUT_PORT;
					} else if (kinds_ok && one_delta && small && !overcap_hidden_read) {
						// (--belt-v2-packed-quiet) Eligibility check for suppressing small phase shifts on packed splitter-input chains:
						// never rings, only splitter-input / joined splitter-input chains, same count & kinds, E and R packed (gap == GAP),
						// and matched run around E on L packed.
						int32_t pq_ea = -1, pq_eb = -1;
						auto packed_quiet_ok = [&]() -> bool {
							if (st.packed_quiet <= 0 || L.next_line == li || !kinds_ok || E.size() != R.size() || E.size() < 2) {
								return false;
							}
							if (!is_splitter_chain(eng, li)) {
								return false;
							}
							for (size_t q = 0; q + 1 < E.size(); ++q) {
								if (E[q + 1].pos - E[q].pos != GAP) {
									return false;
								}
							}
							for (size_t q = 0; q + 1 < R.size(); ++q) {
								if (R[q + 1].pos - R[q].pos != GAP) {
									return false;
								}
							}
							int32_t ea = INT32_MAX, eb = INT32_MIN;
							for (const PItem &e : E) {
								auto it = lmap.find(e.uid);
								if (it == lmap.end()) {
									return false;
								}
								ea = std::min(ea, it->second);
								eb = std::max(eb, it->second);
							}
							if (ea > eb || eb - ea + 1 != int32_t(E.size())) {
								return false;
							}
							for (int32_t i = ea; i < eb; ++i) {
								if (all[size_t(i + 1)].place - all[size_t(i)].place != GAP) {
									return false;
								}
							}
							pq_ea = ea;
							pq_eb = eb;
							return true;
						};
						// (BUS_SHIFT_PACKED) Decompose |d| >= GAP shifts on packed runs into whole-slot ID offset k + tiny
						// phase residual r (|r| <= GAP/2), avoiding carving holes or exploding provisionals; cap physical
						// shifts on packed runs to <= 2*GAP.
						bool packed_handled = false;
						// (BUS_SHIFT_FAR, BUS_RING_FAR) the shift is further than the lane can have run since its reads
						const auto shift_too_far = [&]() -> bool {
							const auto read_tick = [&](int32_t qpi) -> int64_t {
								const auto it = st.read_at.find(eng.pieces[size_t(qpi)].key);
								return it == st.read_at.end() || it->second > o.tick ? -1 : it->second;
							};
							int64_t newest = -1;
							for (int32_t qpi : L.pieces) {
								newest = std::max(newest, read_tick(qpi));
							}
							int64_t oldest = read_tick(pi);
							for (const RItem &r : R) {
								const auto it = lmap.find(r.uid);
								const int32_t qpi = it != lmap.end() ? eng.piece_at(L, all[size_t(it->second)].place) : -1;
								if (qpi >= 0) {
									oldest = std::min(oldest, read_tick(qpi));
								}
							}
							const int64_t since = dds.size() == 1 ? newest : oldest;
							return since >= 0 && int64_t(std::abs(d)) > 2 * GAP + (o.tick - since) * int64_t(L.speed);
						};
						// the names read are wrong where the engine has them: unknown names there, only this belt written
						const auto write_read_belt_only = [&]() {
							for (const RItem &r : R) {
								const auto it = lmap.find(r.uid);
								if (it != lmap.end()) {
									const int32_t place = all[size_t(it->second)].place;
									if ((place < lo || place >= hi) && JunctionCalls::relabel(eng, o.tick, o.piece, r.uid, temp_uid())) {
										events++;
									}
									continue;
								}
								int32_t at = find_near_j(eng, st, li, r.uid);
								at = at >= 0 ? at : eng.find_uid(r.uid);
								if (at >= 0 && at != li) {
									eng.apply_now(ev_take(o.tick, r.uid, eng.pieces[eng.lines[size_t(at)].pieces.front()].key));
									events++;
								}
							}
							line_all(eng, eng.lines[size_t(li)], all);
							lmap.clear();
							for (size_t q = 0; q < all.size(); ++q) {
								lmap[all[q].uid] = int32_t(q);
							}
							Event ps;
							ps.tick = o.tick;
							ps.kind = EV_PIECE_SET;
							ps.flags = EVF_WIRE;
							ps.piece = o.piece;
							fill_read_snaps(eng, pi, o.piece, R, E, all, lmap, lo, hi, ps.snap, st.hidden_gap);
							eng.apply_now(ps);
							events++;
							outcome = OUT_WHOLE;
						};
						if ((st.bus_fix & BUS_RING_FAR) && L.next_line == li && std::abs(d) > 2 * GAP &&
								(int64_t(all.size()) * GAP * 4 >= int64_t(L.length) * 3 || shift_too_far())) {
							write_read_belt_only();
							st.shifts_ring_far++;
							packed_handled = true;
						}
						if ((st.bus_fix & BUS_SHIFT_PACKED) && have_d && std::abs(d) >= GAP && L.next_line != li && !all.empty()) {
							const int32_t k = int32_t(std::llround(double(-d) / double(GAP)));
							const int32_t r_raw = d + k * GAP;
							int32_t ma = INT32_MAX, mb = INT32_MIN;
							int32_t dst_lo = INT32_MAX, dst_hi = INT32_MIN;
							for (size_t q = 0; q < R.size(); ++q) {
								auto it = lmap.find(R[q].uid);
								if (it != lmap.end()) {
									const int32_t src = it->second;
									ma = std::min(ma, src);
									mb = std::max(mb, src);
									dst_lo = std::min(dst_lo, src - k);
									dst_hi = std::max(dst_hi, src - k);
								}
							}
							bool quiet_r = (r_raw != 0 && std::abs(r_raw) <= st.packed_quiet && xs.empty() &&
									ma <= mb && packed_quiet_ok() && ma - pq_ea == k && mb - pq_eb == k);
							if (quiet_r) {
								for (size_t q = 0; q < R.size(); ++q) {
									if (std::abs(R[q].pos - E[q].pos) > st.packed_quiet) {
										quiet_r = false;
										break;
									}
								}
							}
							const int32_t r = quiet_r ? 0 : r_raw;
							auto try_packed = [&](int32_t max_gap) -> bool {
								if (k == 0 || ma > mb) {
									return false;
								}
								int32_t pa = ma, pb = mb;
								while (pa > 0 && all[size_t(pa)].place - all[size_t(pa - 1)].place <= max_gap) {
									pa--;
								}
								while (pb + 1 < int32_t(all.size()) && all[size_t(pb + 1)].place - all[size_t(pb)].place <= max_gap) {
									pb++;
								}
								if (k < 0 && pa > 0 && max_gap < GAP + 16 &&
										all[size_t(pa)].place - all[size_t(pa - 1)].place <= GAP + 16) {
									return false;
								}
								if (pb - pa + 1 < 2 || dst_lo < pa || dst_hi > pb) {
									return false;
								}
								if (quiet_r && (pq_ea < pa || pq_eb > pb)) {
									return false;
								}
								for (int32_t i = pa; i < pb; ++i) {
									if (all[size_t(i + 1)].place - all[size_t(i)].place > max_gap) {
										return false;
									}
								}
								if (pa > 0 && all[size_t(pa)].place + r < all[size_t(pa - 1)].place + GAP) {
									return false;
								}
								if (pb + 1 < int32_t(all.size()) && all[size_t(pb)].place + r + GAP > all[size_t(pb + 1)].place) {
									return false;
								}
								if (!quiet_r) {
									for (const RItem &ri : R) {
										const int32_t rp = lo + ri.pos;
										if (rp < 0 || rp >= L.length) {
											return false;
										}
										if (pa > 0 && rp < all[size_t(pa - 1)].place + GAP) {
											return false;
										}
										if (pb + 1 < int32_t(all.size()) && rp + GAP > all[size_t(pb + 1)].place) {
											return false;
										}
									}
								}
								bool keep_front_ok = (k < 0 && pa == 0 && all[0].place < GAP && ma > pa &&
										all[size_t(ma - 1)].place < lo && (!quiet_r || ma <= pq_ea));
								if (keep_front_ok && !quiet_r) {
									const int32_t front_lim = all[size_t(ma - 1)].place + GAP;
									for (const RItem &ri : R) {
										if (lo + ri.pos < front_lim) {
											keep_front_ok = false;
											break;
										}
									}
								}
								const bool keep_front = keep_front_ok;
								const int32_t shift_a = keep_front ? ma : pa;
								if (shift_a == 0 && all.front().place < lo) {
									if (L.end == END_SPLIT && all.front().place + r < 0) {
										return false;
									}
									if (is_splitter_output_line(eng, st, li)) {
										if (all.front().place + r < 0) {
											return false;
										}
										if (k > 0 && (L.end == END_DEAD || !L.sink_free || line_end_backed(eng, li, o.tick))) {
											return false;
										}
									}
								}
								for (int32_t q : xs) {
									const RItem &ri = R[size_t(q)];
									int32_t at = find_near_j(eng, st, li, ri.uid);
									if (at < 0) {
										const int32_t at2 = eng.find_uid(ri.uid);
										if (at2 >= 0 && at2 != li) {
											at = at2;
										}
									}
									if (at >= 0) {
										eng.apply_now(ev_take(o.tick, ri.uid, eng.pieces[eng.lines[size_t(at)].pieces.front()].key));
										events++;
									}
								}
								struct BuiltItem {
									int32_t place;
									Item it;
									uint8_t flags = 0;
								};
								auto copy_prov = [&](const PItem &src, Item &dst) {
									if (!provisional(src.uid)) {
										dst.put_tick = src.put_tick;
										dst.from_line = src.from_line;
									}
								};
								auto copy_r_prov = [&](const RItem &ri, Item &dst) {
									if (!provisional(ri.uid)) {
										auto lit = lmap.find(ri.uid);
										if (lit != lmap.end()) {
											const PItem &prev = all[size_t(lit->second)];
											if (prev.kind == ri.kind && prev.stack == ri.stack) {
												dst.put_tick = prev.put_tick;
												dst.from_line = prev.from_line;
											}
										}
									}
								};
								std::vector<BuiltItem> built;
								built.reserve(all.size() + R.size());
								bool prev_kept = false;
								int32_t prev_kp = INT32_MIN;
								for (int32_t q = 0; q < shift_a; ++q) {
									if (!quiet_r && all[size_t(q)].place >= lo && all[size_t(q)].place < hi) {
										prev_kept = false;
										continue;
									}
									const PItem &src = all[size_t(q)];
									Item it;
									it.uid = src.uid;
									it.kind = src.kind;
									it.stack = src.stack;
									it.spoil_tick = src.spoil_tick;
									copy_prov(src, it);
									if (prev_kept && src.observed_gap > 0 && src.observed_gap < GAP &&
											src.place - prev_kp == src.observed_gap) {
										it.observed_gap = src.observed_gap;
									}
									built.push_back({ src.place, it, 0 });
									prev_kept = true;
									prev_kp = src.place;
								}
								prev_kept = false;
								prev_kp = INT32_MIN;
								for (int32_t q = pb + 1; q < int32_t(all.size()); ++q) {
									if (!quiet_r && all[size_t(q)].place >= lo && all[size_t(q)].place < hi) {
										prev_kept = false;
										continue;
									}
									const PItem &src = all[size_t(q)];
									Item it;
									it.uid = src.uid;
									it.kind = src.kind;
									it.stack = src.stack;
									it.spoil_tick = src.spoil_tick;
									copy_prov(src, it);
									if (prev_kept && src.observed_gap > 0 && src.observed_gap < GAP &&
											src.place - prev_kp == src.observed_gap) {
										it.observed_gap = src.observed_gap;
									}
									built.push_back({ src.place, it, 0 });
									prev_kept = true;
									prev_kp = src.place;
								}
								if (quiet_r) {
									// Pure in-place k-slot ID shift keeping every slot's exact physical place (r == 0)
									for (int32_t q = shift_a; q <= pb; ++q) {
										Item it;
										uint8_t fl = 0;
										if (q >= pq_ea && q <= pq_eb) {
											const RItem &ri = R[size_t(q - pq_ea)];
											it.uid = ri.uid;
											it.kind = ri.kind;
											it.stack = ri.stack;
											it.spoil_tick = ri.spoil_tick;
											copy_r_prov(ri, it);
											fl = SNAP_OBSERVED;
										} else {
											const int32_t src = q + k;
											if (src >= shift_a && src <= pb && !rset.count(all[size_t(src)].uid)) {
												it.uid = all[size_t(src)].uid;
												it.kind = all[size_t(src)].kind;
												it.stack = all[size_t(src)].stack;
												it.spoil_tick = all[size_t(src)].spoil_tick;
												copy_prov(all[size_t(src)], it);
											} else if (st.packed_no_dup && src >= shift_a && src <= pb && rset.count(all[size_t(src)].uid)) {
												continue;
											} else {
												it.uid = temp_uid();
												it.kind = all[size_t(q)].kind;
												it.stack = all[size_t(q)].stack;
												it.spoil_tick = all[size_t(q)].spoil_tick;
											}
										}
										built.push_back({ all[size_t(q)].place, it, fl });
									}
								} else {
									for (int32_t q = shift_a; q <= pb; ++q) {
										const int32_t np = all[size_t(q)].place + r;
										if (np < 0 || np >= L.length) {
											continue;
										}
										if (np >= lo && np < hi) {
											continue;
										}
										if (keep_front && np < all[size_t(shift_a - 1)].place + GAP) {
											continue;
										}
										bool clash = false;
										for (const RItem &ri : R) {
											if (std::abs(np - (lo + ri.pos)) < GAP) {
												clash = true;
												break;
											}
										}
										if (clash) {
											continue;
										}
										Item it;
										const int32_t src = q + k;
										if (src >= shift_a && src <= pb && !rset.count(all[size_t(src)].uid)) {
											it.uid = all[size_t(src)].uid;
											it.kind = all[size_t(src)].kind;
											it.stack = all[size_t(src)].stack;
											it.spoil_tick = all[size_t(src)].spoil_tick;
											copy_prov(all[size_t(src)], it);
										} else if (st.packed_no_dup && src >= shift_a && src <= pb && rset.count(all[size_t(src)].uid)) {
											continue;
										} else {
											it.uid = temp_uid();
											it.kind = all[size_t(q)].kind;
											it.stack = all[size_t(q)].stack;
											it.spoil_tick = all[size_t(q)].spoil_tick;
										}
										built.push_back({ np, it, 0 });
									}
									const bool r_overcap = int32_t(R.size()) > (hi - lo + GAP - 1) / GAP &&
											gap_shape_ok(eng.pieces[size_t(pi)].shape, st.hidden_gap);
									for (size_t qi = 0; qi < R.size(); ++qi) {
										const RItem &ri = R[qi];
										Item it;
										it.uid = ri.uid;
										it.kind = ri.kind;
										it.stack = ri.stack;
										it.spoil_tick = ri.spoil_tick;
										copy_r_prov(ri, it);
										if (r_overcap && qi > 0) {
											const int32_t gap = ri.pos - R[qi - 1].pos;
											if (gap > 0 && gap < GAP) {
												it.observed_gap = gap;
											}
										}
										built.push_back({ lo + ri.pos, it, SNAP_OBSERVED });
									}
								}
								std::stable_sort(built.begin(), built.end(),
										[](const BuiltItem &a, const BuiltItem &b) {
											return a.place < b.place;
										});
								Event ev;
								ev.tick = o.tick;
								ev.kind = EV_REBUILD;
								ev.flags = EVF_WIRE;
								ev.piece = eng.pieces[L.pieces.front()].key;
								ev.snap.reserve(built.size());
								for (const BuiltItem &b : built) {
									const int32_t bpi = eng.piece_at(L, b.place);
									if (bpi < 0) {
										continue;
									}
									SnapItem sn;
									sn.piece = eng.pieces[size_t(bpi)].key;
									sn.pos = b.place - eng.pieces[size_t(bpi)].off;
									sn.uid = b.it.uid;
									sn.kind = b.it.kind;
									sn.stack = b.it.stack;
									sn.spoil_tick = b.it.spoil_tick;
									sn.observed_gap = b.it.observed_gap;
									sn.put_tick = b.it.put_tick;
									sn.from_line = b.it.from_line;
									sn.flags = b.flags;
									ev.snap.push_back(sn);
								}
								eng.apply_now(ev);
								events++;
								bool same_places = (r == 0 && built.size() == all.size());
								for (size_t i = 0; same_places && i < built.size(); ++i) {
									same_places = (built[i].place == all[i].place);
								}
								if (same_places) {
									outcome = OUT_RELABEL;
									st.shift_packed_relabel++;
									if (quiet_r) {
										st.packed_quiet_skips++;
									}
									if (st.rw_on) {
										st.rw.push_back(o.tick);
										st.rw.push_back(o.piece);
										st.rw.push_back(RW_RELABEL);
										st.rw.push_back(1);
										st.rw.push_back(0);
										st.rw.push_back(0);
									}
								} else {
									outcome = OUT_SHIFT;
									st.shift_packed++;
								}
								return true;
							};
							const bool sink_blocks_front = (L.end == END_SINK && d < 0 && !all.empty() &&
									all.front().block >= 0 && size_t(all.front().block) < shift_blocks.size() &&
									shift_blocks[size_t(all.front().block)] && all.front().place + d < 0);
							const bool sink_interior_overflow = (sink_blocks_front && !L.sink_loader && pi != L.pieces.front() &&
									d < -std::max<int32_t>(4 * GAP, 12 * L.speed));
							const bool is_non_sink = (L.end != END_SINK);
							bool far_back = false; // (BUS_SHIFT_FAR)
							if ((st.bus_fix & BUS_SHIFT_FAR) && !is_non_sink && d > 2 * GAP) {
								far_back = shift_too_far();
								st.shifts_far += far_back ? 1 : 0;
							}
							const bool allow_sink_cap = is_non_sink || (st.sink_shift_cap && sink_interior_overflow);
							if (far_back) {
								write_read_belt_only();
							}
							packed_handled = far_back || (is_non_sink && (try_packed(GAP) || try_packed(GAP + 16)));
							if (!packed_handled && allow_sink_cap && std::abs(d) > 2 * GAP) {
								int32_t packed_pairs = 0;
								for (size_t i = 0; i + 1 < all.size(); ++i) {
									if (all[i].block >= 0 && size_t(all[i].block) < shift_blocks.size() && shift_blocks[size_t(all[i].block)] &&
											all[i + 1].place - all[i].place == GAP) {
										packed_pairs++;
									}
								}
								const bool drops_front = (L.end != END_SINK && d < -2 * GAP && all.front().block >= 0 &&
										size_t(all.front().block) < shift_blocks.size() && shift_blocks[size_t(all.front().block)] &&
										all.front().place + d < 0 &&
										!(L.end == END_SPLIT || is_splitter_output_line(eng, st, li)));
								if (packed_pairs >= 3 || drops_front || sink_interior_overflow) {
									for (int32_t q : xs) {
										const RItem &ri = R[size_t(q)];
										int32_t at = find_near_j(eng, st, li, ri.uid);
										if (at < 0) {
											const int32_t at2 = eng.find_uid(ri.uid);
											if (at2 >= 0 && at2 != li) {
												at = at2;
											}
										}
										if (at >= 0) {
											eng.apply_now(ev_take(o.tick, ri.uid, eng.pieces[eng.lines[size_t(at)].pieces.front()].key));
											events++;
										}
									}
									Event ev;
									ev.tick = o.tick;
									ev.kind = EV_REBUILD;
									ev.flags = EVF_WIRE;
									ev.piece = eng.pieces[L.pieces.front()].key;
									bool prev_kept = false;
									int32_t prev_kp = INT32_MIN;
									for (size_t q = 0; q < all.size(); ++q) {
										const PItem &p = all[q];
										if (p.place >= lo && p.place < hi) {
											prev_kept = false;
											continue;
										}
										bool clash = false;
										for (const RItem &ri : R) {
											if (std::abs(p.place - (lo + ri.pos)) < GAP) {
												clash = true;
												break;
											}
										}
										if (clash) {
											prev_kept = false;
											continue;
										}
										const int32_t bpi = eng.piece_at(L, p.place);
										if (bpi < 0) {
											prev_kept = false;
											continue;
										}
										SnapItem sn;
										sn.piece = eng.pieces[size_t(bpi)].key;
										sn.pos = p.place - eng.pieces[size_t(bpi)].off;
										if (rset.count(p.uid)) {
											const bool near_prev = (q > 0 && p.place - all[q - 1].place <= GAP + 8);
											const bool near_next = (q + 1 < all.size() && all[q + 1].place - p.place <= GAP + 8);
											if (!near_prev && !near_next) {
												prev_kept = false;
												continue;
											}
											sn.uid = temp_uid();
											prev_kept = false;
										} else {
											sn.uid = p.uid;
											if (!provisional(p.uid)) {
												sn.put_tick = p.put_tick;
												sn.from_line = p.from_line;
											}
											if (prev_kept && p.observed_gap > 0 && p.observed_gap < GAP &&
													p.place - prev_kp == p.observed_gap &&
													gap_shape_ok(eng.pieces[size_t(bpi)].shape, st.hidden_gap) &&
													eng.piece_at(L, prev_kp) == bpi) {
												sn.observed_gap = p.observed_gap;
											}
											prev_kept = true;
											prev_kp = p.place;
										}
										sn.kind = p.kind;
										sn.stack = p.stack;
										sn.spoil_tick = p.spoil_tick;
										ev.snap.push_back(sn);
									}
									const bool cap_overcap = int32_t(R.size()) > (hi - lo + GAP - 1) / GAP &&
											gap_shape_ok(eng.pieces[size_t(pi)].shape, st.hidden_gap);
									for (size_t qi = 0; qi < R.size(); ++qi) {
										const RItem &ri = R[qi];
										SnapItem sn;
										sn.piece = o.piece;
										sn.pos = ri.pos;
										sn.uid = ri.uid;
										sn.kind = ri.kind;
										sn.stack = ri.stack;
										sn.spoil_tick = ri.spoil_tick;
										sn.flags = SNAP_OBSERVED;
										if (!provisional(ri.uid)) {
											auto lit = lmap.find(ri.uid);
											if (lit != lmap.end()) {
												const PItem &prev = all[size_t(lit->second)];
												if (prev.kind == ri.kind && prev.stack == ri.stack) {
													sn.put_tick = prev.put_tick;
													sn.from_line = prev.from_line;
												}
											}
										}
										if (cap_overcap && qi > 0) {
											const int32_t gap = ri.pos - R[qi - 1].pos;
											if (gap > 0 && gap < GAP) {
												sn.observed_gap = gap;
											}
										}
										ev.snap.push_back(sn);
									}
									eng.apply_now(ev);
									events++;
									st.shift_packed_cap++;
									outcome = OUT_WHOLE;
									packed_handled = true;
								}
							}
							if (packed_handled && !far_back && L.end == END_SINK && !L.sink_loader && eng.lines[size_t(li)].sink_free && d >= GAP) {
								const Line &L2 = eng.lines[size_t(li)];
								if (!L2.pieces.empty() && !L2.blocks.empty() &&
										L2.blocks.front().place >= 0 && L2.blocks.front().place < GAP) {
									Event sink_ev;
									sink_ev.tick = o.tick;
									sink_ev.kind = EV_SINK;
									sink_ev.mode = 0;
									sink_ev.flags = EVF_WIRE;
									sink_ev.piece = eng.pieces[size_t(L2.pieces.front())].key;
									sink_ev.pos = L2.blocks.front().place;
									eng.apply_now(sink_ev);
									events++;
									st.sink_holds++;
								}
							}
						}
						if (!packed_handled && have_d && d != 0 && std::abs(d) <= st.packed_quiet && packed_quiet_ok()) {
							// (--belt-v2-packed-quiet) Skip small physical phase shift on packed splitter-input chain (0 untch)
							st.packed_quiet_skips++;
							outcome = relabeled ? OUT_RELABEL : OUT_SAME;
							packed_handled = true;
						}
						if (!packed_handled && have_d && xs.empty() && ms.empty() &&
								wall_quiet_at_stop(L, li, st.wall_quiet, d, shift_blocks)) {
							// (--belt-v2-wall-quiet) front block already rests at its stop wall; a +1..n backward shift
							// from curve fixed(len) rounding would walk right back down on the next tick.
							st.wall_quiet_skips++;
							outcome = relabeled ? OUT_RELABEL : OUT_SAME;
							packed_handled = true;
						}
						if (!packed_handled && st.shift_quiet > 0 && have_d && d != 0 && std::abs(d) <= st.shift_quiet &&
								xs.empty() && ms.empty()) {
							// (--belt-v2-shift-quiet) every item of the read is the engine's and all are off by the same
							// few units: a sub-tick phase, not a block off; leave it, the next read says the same
							st.shift_quiet_skips++;
							outcome = relabeled ? OUT_RELABEL : OUT_SAME;
							packed_handled = true;
						}
						if (!packed_handled) {
						// SHIFT: the blocks of the items both have, moved by d, whole; the port events of the read with it
						removed.clear();
						added.clear();
						for (int32_t q : ms) {
							removed.insert(E[size_t(q)].uid);
						}
						for (int32_t q : xs) {
							const RItem &r = R[size_t(q)];
							const int32_t at = find_near_j(eng, st, li, r.uid);
							if (at >= 0) {
								eng.apply_now(ev_take(o.tick, r.uid, eng.pieces[eng.lines[at].pieces.front()].key));
								events++;
							}
							removed.insert(r.uid);
							added.push_back({o.piece, r.pos, r.uid, r.kind, r.stack, r.spoil_tick});
						}
						moved.clear();
						bool use_moved = false;
						if (st.shift_tail && L.next_line == li && st.ring_shift == 3 && c_lo <= c_hi_e) {
							// (--belt-v2-ring-shift=both) the run round the read's items both ways: a shift towards the
							// front moves the packed items ahead too, else they hold the moved ones back a tick later
							line_all(eng, L, all);
							for (const PItem &p : all) {
								if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
									moved[p.uid] = p.place + d;
								}
							}
							shift_blocks.clear();
							use_moved = true;
							shift_run(eng, L, d, c_lo, c_hi_e, moved, st, st.ring_wrap ? L.length : 0);
						} else if (st.shift_tail && L.next_line == li) {
							bool wraps_ring = false;
							if (st.ring_wrap && L.length > 0 && st.ring_shift == 0) {
								line_all(eng, L, all);
								for (const PItem &p : all) {
									if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
										const int64_t np = int64_t(p.place) + int64_t(d);
										if (np < 0 || np >= L.length) {
											wraps_ring = true;
											break;
										}
									}
								}
							}
							if (wraps_ring) {
								for (const PItem &p : all) {
									if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
										moved[p.uid] = p.place + d;
									}
								}
								shift_blocks.clear();
								use_moved = true;
							} else {
								shift_tail(eng, L, shift_blocks, d, c_lo, moved);
								use_moved = true;
								if (st.ring_shift == 1 && c_lo <= c_hi_e) {
									shift_run(eng, L, d, c_lo, c_hi_e, moved, st, st.ring_wrap ? L.length : 0);
								} else if (st.ring_shift == 2 && c_lo <= c_hi_e) {
									ring_own(eng, L, c_lo, c_hi_e, moved, st);
								}
							}
						} else if (st.shift_keep && L.next_line != li &&
								shift_span(eng, L, shift_blocks, d, c_lo, c_hi_e, covered, rset, moved,
										(st.bus_fix & BUS_NO_STACK) != 0, &st.no_stack_drops,
										st.shift_no_overlap ? lo : -1, st.shift_no_overlap ? hi : -1)) {
							st.shift_kept++;
							use_moved = true;
						}
						if (st.shift_run && L.next_line != li && c_lo <= c_hi_e) {
							if (!use_moved) {
								line_all(eng, L, all);
								for (const PItem &p : all) {
									if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
										moved[p.uid] = p.place + d;
									}
								}
								shift_blocks.clear();
								use_moved = true;
							}
							shift_run(eng, L, d, c_lo, c_hi_e, moved, st);
						}
						auto fill_room = [&](int32_t from, int32_t to, int32_t kind, int32_t stack, bool unread) -> int {
							return fill_unknown(eng, L, from, to, kind, stack, added, [&](int64_t pk) {
								return unread && (pk == o.piece || batch_read_keys.count(pk) > 0); // (such a belt shows itself what is on it)
							});
						};
						const bool skip_sink_free_front = st.sink_shift_cap && L.end == END_SINK && L.sink_free &&
								!L.sink_loader && !L.pieces.empty() &&
								st.front_seen.count(eng.pieces[L.pieces.front()].key) == 0;
						const bool allow_shift_fill = ((st.bus_fix & BUS_SHIFT_FILL) != 0) && !skip_sink_free_front;
						if (!skip_sink_free_front && !(st.ring_wrap && L.next_line == li) &&
								((st.bus_fix & BUS_SHIFT_FRONT) != 0 || allow_shift_fill) && d > 0 && c_lo <= c_hi_e) {
							// (bus round 18) a backward shift never moves a lead standing at the line's end
							line_all(eng, L, all);
							if (!use_moved) {
								for (const PItem &p : all) {
									if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
										moved[p.uid] = p.place + d;
									}
								}
							}
							if (!all.empty() && all.front().place < GAP && moved.count(all.front().uid)) {
								shift_blocks.clear();
								use_moved = true;
								int32_t kept_hind = -1, first_moved = INT32_MAX;
								const PItem *kh = nullptr;
								for (const PItem &p : all) {
									auto mv = moved.find(p.uid);
									if (mv == moved.end() || removed.count(p.uid)) {
										continue;
									}
									if (p.place < c_lo && !rset.count(p.uid)) {
										moved.erase(mv);
										kept_hind = p.place;
										kh = &p;
									} else {
										first_moved = std::min(first_moved, mv->second);
									}
								}
								for (const SnapItem &a : added) {
									const int32_t api = eng.piece_index(a.piece);
									if (api >= 0) {
										first_moved = std::min(first_moved, eng.pieces[size_t(api)].off + a.pos);
									}
								}
								st.shift_front_kept++;
								if (allow_shift_fill && kh && first_moved != INT32_MAX) {
									st.shift_front_filled += fill_room(kept_hind, first_moved, kh->kind, kh->stack, false);
								}
							}
						}
						if ((st.bus_fix & BUS_SHIFT_ROOM) && d > 0 && c_lo <= c_hi_e && L.next_line != li && L.end != END_SINK) {
							line_all(eng, L, all);
							auto to = [&](const PItem &p) {
								if (use_moved) {
									auto mv = moved.find(p.uid);
									return mv != moved.end() ? mv->second : p.place;
								}
								return p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)] ? p.place + d : p.place;
							};
							for (size_t q = 1; q < all.size(); ++q) {
								const PItem &f = all[q - 1], &b = all[q];
								if (removed.count(f.uid) || removed.count(b.uid) || b.place - f.place > GAP + GAP / 8 || to(f) != f.place ||
										to(b) - f.place < 2 * GAP) {
									continue;
								}
								int32_t until = to(b);
								for (const SnapItem &a : added) {
									const int32_t api = eng.piece_index(a.piece);
									const int32_t ap = api >= 0 ? eng.pieces[size_t(api)].off + a.pos : -1;
									if (ap > f.place) {
										until = std::min(until, ap);
									}
								}
								const int n = fill_room(f.place, until, f.kind, f.stack, true);
								st.shift_rooms += n > 0;
								st.shift_room_items += n;
								break;
							}
						}
						if (st.shift_no_overlap) {
							std::vector<int32_t> target_places;
							for (const PItem &p : all) {
								if (removed.count(p.uid) || !rset.count(p.uid)) {
									continue;
								}
								int32_t fp = p.place;
								if (use_moved) {
									auto mv = moved.find(p.uid);
									if (mv != moved.end()) {
										fp = mv->second;
									}
								} else if (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]) {
									fp = p.place + d;
								}
								if (st.ring_wrap && L.next_line == li && L.length > 0) {
									fp = ring_mod(fp, L.length);
								}
								if (fp >= 0 && fp < L.length) {
									target_places.push_back(fp);
								}
							}
							for (const SnapItem &s : added) {
								const int32_t spi = eng.piece_index(s.piece);
								if (spi >= 0) {
									const int32_t sp = eng.pieces[size_t(spi)].off + s.pos;
									if (sp >= 0 && sp < L.length) {
										target_places.push_back(sp);
									}
								}
							}
							for (const PItem &p : all) {
								if (removed.count(p.uid) || rset.count(p.uid)) {
									continue;
								}
								const bool is_moving = use_moved ? (moved.count(p.uid) > 0)
										: (p.block >= 0 && size_t(p.block) < shift_blocks.size() && shift_blocks[size_t(p.block)]);
								int32_t fp = p.place;
								if (is_moving) {
									fp = use_moved ? moved[p.uid] : (p.place + d);
									if (st.ring_wrap && L.next_line == li && L.length > 0) {
										fp = ring_mod(fp, L.length);
									}
								}
								const bool is_prov = (p.uid & PROVISIONAL) != 0;
								const int32_t thresh = is_prov ? GAP : (GAP / 2);
								const bool check_overlap = (!is_moving) || (fp >= lo && fp < hi);
								if (!check_overlap) {
									continue;
								}
								for (int32_t tp : target_places) {
									if (std::abs(fp - tp) < thresh) {
										removed.insert(p.uid);
										st.shift_overlap_drops++;
										break;
									}
								}
							}
						}
						bool skip_unread_front_drop = false;
						if (d < 0 && !all.empty() && all.front().place < lo &&
								is_splitter_output_line(eng, st, li)) {
							int32_t prev_lo = INT32_MIN, next_hi = INT32_MAX;
							bool drops_unread_front = false;
							for (const PItem &p : all) {
								if (removed.count(p.uid) || rset.count(p.uid)) {
									continue;
								}
								if (p.place < lo) {
									prev_lo = std::max(prev_lo, p.place);
									int32_t np = p.place;
									if (use_moved) {
										auto mv = moved.find(p.uid);
										if (mv != moved.end()) {
											np = mv->second;
										}
									} else if (p.block >= 0 && size_t(p.block) < shift_blocks.size() &&
											shift_blocks[size_t(p.block)]) {
										np = p.place + d;
									}
									if (np < 0) {
										drops_unread_front = true;
									}
								} else if (p.place >= hi) {
									next_hi = std::min(next_hi, p.place);
								}
							}
							const bool front_gap_ok = R.empty() || prev_lo == INT32_MIN ||
									(lo + R.front().pos - prev_lo >= GAP);
							if (drops_unread_front && front_gap_ok) {
								if (!L.pieces.empty()) {
									queue_same_line_ask(st, eng.pieces[size_t(L.pieces.front())].key);
								}
								const bool back_gap_ok = R.empty() || next_hi == INT32_MAX ||
										(next_hi - (lo + R.back().pos) >= GAP);
								if (back_gap_ok) {
									Event ev;
									ev.tick = o.tick;
									ev.kind = EV_PIECE_SET;
									ev.flags = EVF_WIRE;
									ev.piece = o.piece;
									fill_read_snaps(eng, pi, o.piece, R, E, all, lmap, lo, hi, ev.snap, st.hidden_gap);
									eng.apply_now(ev);
									events++;
									outcome = OUT_WHOLE;
									skip_unread_front_drop = true;
								} else {
									if (!use_moved) {
										for (const PItem &p : all) {
											if (p.place >= lo && p.block >= 0 && size_t(p.block) < shift_blocks.size() &&
													shift_blocks[size_t(p.block)]) {
												moved[p.uid] = p.place + d;
											}
										}
										shift_blocks.clear();
										use_moved = true;
									} else {
										for (const PItem &p : all) {
											if (p.place < lo) {
												moved.erase(p.uid);
											}
										}
									}
								}
							}
						}
						if (!skip_unread_front_drop) {
							if (use_moved) {
								events += compose(eng, li, shift_blocks, 0, removed, added, &moved, false, st.hidden_gap, st.ring_wrap);
							} else {
								events += compose(eng, li, shift_blocks, d, removed, added, nullptr, false, st.hidden_gap, st.ring_wrap);
							}
							outcome = OUT_SHIFT;
							const bool sink_rehold_ok = (d >= 24 && xs.empty() && ms.empty()) ||
									(st.sink_shift_rehold && d >= GAP && (d % GAP == 0) && have_d && !dds.empty());
							if (L.end == END_SINK && !L.sink_loader && eng.lines[size_t(li)].sink_free &&
									E.size() >= 2 && R.size() == E.size() && sink_rehold_ok) {
								bool er_packed = true;
								for (size_t q = 0; q + 1 < E.size(); ++q) {
									if (E[q + 1].pos - E[q].pos != GAP || R[q + 1].pos - R[q].pos != GAP) {
										er_packed = false;
										break;
									}
								}
								const Line &L2 = eng.lines[size_t(li)];
								if (er_packed && !L2.pieces.empty() && !L2.blocks.empty() &&
										L2.blocks.front().place >= 0 && L2.blocks.front().place < GAP) {
									Event sink_ev;
									sink_ev.tick = o.tick;
									sink_ev.kind = EV_SINK;
									sink_ev.mode = 0;
									sink_ev.flags = EVF_WIRE;
									sink_ev.piece = eng.pieces[size_t(L2.pieces.front())].key;
									sink_ev.pos = L2.blocks.front().place;
									eng.apply_now(sink_ev);
									events++;
									st.sink_holds++;
								}
							}
						}
						}
					} else {
						// WHOLE: check same-line packed collisions before compose / EV_PIECE_SET.
						if (try_same_line_packed_case_a(eng, st, li, pi, o.piece, o.tick, lo, hi, R, rset, E, all, lmap, events, &batch_read_keys)) {
							outcome = OUT_WHOLE;
						} else {
						removed.clear();
						added.clear();
						moved.clear();
						int32_t dm = 0;
						if (!dds.empty()) {
							std::nth_element(dds.begin(), dds.begin() + dds.size() / 2, dds.end());
							dm = dds[dds.size() / 2];
						}
						for (const PItem &e : E) {
							if (rset.count(e.uid)) {
								continue;
							}
							const int32_t np = e.place + dm;
							if (np >= lo && np < hi) {
								removed.insert(e.uid);
							} else if (st.whole_carry_guard) {
								// Only carry off-piece items that stay in [0, L.length) and don't collide (< GAP/2)
								// with unread items outside [lo, hi), earlier carried items, or R targets.
								bool keep_move = (np >= 0 && np < L.length);
								if (keep_move) {
									for (const PItem &p : all) {
										if (p.uid == e.uid || rset.count(p.uid)) {
											continue;
										}
										if (p.place >= lo && p.place < hi) {
											continue;
										}
										if (std::abs(p.place - np) < GAP / 2) {
											keep_move = false;
											break;
										}
									}
								}
								if (keep_move) {
									for (const auto &mv : moved) {
										if (std::abs(mv.second - np) < GAP / 2) {
											keep_move = false;
											break;
										}
									}
								}
								if (keep_move) {
									for (const RItem &ri : R) {
										if (std::abs((lo + ri.pos) - np) < GAP / 2) {
											keep_move = false;
											break;
										}
									}
								}
								if (keep_move) {
									moved[e.uid] = np;
								} else {
									removed.insert(e.uid);
								}
							} else {
								moved[e.uid] = np;
							}
						}
						for (const RItem &r : R) {
							if (!lmap.count(r.uid)) {
								int32_t at = find_near_j(eng, st, li, r.uid);
								if (at < 0 && r.uid != 0) {
									const int32_t at2 = eng.find_uid(r.uid);
									if (at2 >= 0 && at2 != li) {
										at = at2;
									}
								}
								if (at >= 0) {
									eng.apply_now(ev_take(o.tick, r.uid, eng.pieces[eng.lines[size_t(at)].pieces.front()].key));
									events++;
								}
							}
							removed.insert(r.uid);
							SnapItem sn;
							sn.piece = o.piece;
							sn.pos = r.pos;
							sn.uid = r.uid;
							sn.kind = r.kind;
							sn.stack = r.stack;
							sn.spoil_tick = r.spoil_tick;
							sn.flags = SNAP_OBSERVED;
							if (!provisional(r.uid)) {
								auto lit = lmap.find(r.uid);
								if (lit != lmap.end()) {
									const PItem &prev = all[size_t(lit->second)];
									if (prev.kind == r.kind && prev.stack == r.stack) {
										sn.put_tick = prev.put_tick;
										sn.from_line = prev.from_line;
									}
								}
							}
							added.push_back(sn);
						}
						// Only a complete read proves a sub-pitch interval. A crowded
						// prediction or (when hidden_gap is off) a hidden underground span is not such evidence.
						if (gap_shape_ok(eng.pieces[pi].shape, st.hidden_gap)) {
							if (int32_t(R.size()) > (hi - lo + GAP - 1) / GAP) {
								for (size_t q = 1; q < added.size(); ++q) {
									const int32_t gap = added[q].pos - added[q - 1].pos;
									if (gap > 0 && gap < GAP) {
										added[q].observed_gap = gap;
									}
								}
							} else if (E.size() >= 2 && added.size() >= 2) {
								for (size_t q = 1; q < added.size(); ++q) {
									const int32_t gap = added[q].pos - added[q - 1].pos;
									if (gap <= 0 || gap >= GAP) {
										continue;
									}
									for (size_t eq = 1; eq < E.size(); ++eq) {
										if (E[eq].uid == added[q].uid && E[eq - 1].uid == added[q - 1].uid &&
												E[eq].observed_gap == gap) {
											added[q].observed_gap = gap;
											break;
										}
									}
								}
							}
						}
						std::unordered_set<int32_t> keep_qpis;
						const bool use_piece_set = moved.empty() && !st.whole_preserve;
						handle_same_line_case_b(eng, st, li, o.tick, lo, hi, R, rset, all, lmap,
								use_piece_set ? nullptr : &moved, &removed, events, &batch_read_keys,
								st.same_line_keep ? &keep_qpis : nullptr);
						if (use_piece_set && keep_qpis.empty()) {
							// Piece-scoped rewrite avoids freezing unread pieces on the same line into an EV_REBUILD.
							Event ev;
							ev.tick = o.tick;
							ev.kind = EV_PIECE_SET;
							ev.flags = EVF_WIRE;
							ev.piece = o.piece;
							fill_read_snaps(eng, pi, o.piece, R, E, all, lmap, lo, hi, ev.snap, st.hidden_gap);
							eng.apply_now(ev);
							events += 1;
							outcome = OUT_WHOLE;
						} else {
							if ((st.whole_preserve || !keep_qpis.empty()) && L.end != END_SINK && !R.empty()) {
								for (size_t q = 0; q < all.size(); ++q) {
									const PItem &p = all[q];
									if ((p.place >= lo && p.place < hi) || !rset.count(p.uid)) {
										continue;
									}
									const int32_t bpi = eng.piece_at(L, p.place);
									if (bpi < 0) {
										continue;
									}
									const bool in_keep = keep_qpis.count(bpi) > 0;
									if (!st.whole_preserve && !in_keep) {
										continue;
									}
									if (st.whole_preserve && !in_keep) {
										const bool near_prev = (q > 0 && p.place - all[q - 1].place <= GAP + 8);
										const bool near_next = (q + 1 < all.size() && all[q + 1].place - p.place <= GAP + 8);
										if (!near_prev && !near_next) {
											continue;
										}
									}
									bool clash = false;
									for (const RItem &ri : R) {
										if (std::abs(p.place - (lo + ri.pos)) < GAP) {
											clash = true;
											break;
										}
									}
									for (const auto &mv : moved) {
										if (clash || std::abs(p.place - mv.second) < GAP) {
											clash = true;
											break;
										}
									}
									if (clash) {
										continue;
									}
									SnapItem sn;
									sn.piece = eng.pieces[size_t(bpi)].key;
									sn.pos = p.place - eng.pieces[size_t(bpi)].off;
									sn.uid = temp_uid();
									sn.kind = p.kind;
									sn.stack = p.stack;
									sn.spoil_tick = p.spoil_tick;
									added.push_back(sn);
									if (st.whole_preserve) {
										st.whole_preserved++;
									}
								}
							}
							shift_blocks.clear();
							events += compose(eng, li, shift_blocks, 0, removed, added, &moved, false, st.hidden_gap, st.ring_wrap);
							outcome = OUT_WHOLE;
						}
						}
					}
				}
			}
		}
		if (deferred) {
			rw_line = -1;
			cp_line = -1;
			continue;
		}
		if (o.type == OBS_READ && !st.compare_only && (st.bus_fix & (BUS_SHIFT_FAR | BUS_RING_FAR))) {
			st.read_at[o.piece] = o.tick;
		}
		if (o.type == OBS_READ && !st.compare_only && (st.bus_fix & BUS_STAND_FILL) && pi >= 0 &&
				stand_fill(eng, st, o.piece, pi, o.tick, flat + o.at, o.n)) {
			events++;
		}
		if (cp_line >= 0 && (outcome == OUT_SHIFT || outcome == OUT_WHOLE)) {
			const Line &CL = eng.lines[size_t(cp_line)];
			line_all(eng, CL, all);
			cp_after_cnt.clear();
			for (const PItem &p : all) {
				const int32_t qpi = eng.piece_at(CL, p.place);
				if (qpi >= 0) {
					cp_after_cnt[qpi]++;
				}
			}
			for (const auto &kv : cp_before_cnt) {
				const int32_t qpi = kv.first;
				const int32_t b_cnt = kv.second;
				if (qpi == pi || qpi < 0 || size_t(qpi) >= eng.pieces.size()) {
					continue;
				}
				const Piece &Q = eng.pieces[size_t(qpi)];
				if (Q.shape == SHAPE_HIDDEN || batch_read_keys.count(Q.key) > 0) {
					continue;
				}
				auto ait = cp_after_cnt.find(qpi);
				const int32_t a_cnt = (ait == cp_after_cnt.end()) ? 0 : ait->second;
				const bool stolen = cp_stolen_pi.count(qpi) > 0;
				const bool emptied = (b_cnt >= 3 && a_cnt == 0);
				if ((stolen && a_cnt < b_cnt) || emptied) {
					push_ask_leveled(st, Q.key, 5);
				}
			}
		}
		cp_line = -1;
		if (rw_line >= 0 && (outcome == OUT_PORT || outcome == OUT_SHIFT || outcome == OUT_WHOLE)) {
			log_rewrites(eng, rw_line, rw_before, o.tick, outcome, st, nullptr, &rw_coal);
		}
		rw_line = -1;
		st.observed++;
		st.by_outcome[outcome]++;
		st.events += events;
		nb_emit(oi, o.type == OBS_CHECK_EX ? OBS_CHECK : o.type, o.piece, o.tick, outcome, events);
	}
	nb_flush();
	if (st.rw_coalesce) {
		rw_coal.flush(st.rw);
	}
	if (nb_batch) {
		out.insert(out.end(), nb_out.begin(), nb_out.end());
	}
	st.events += sink_first_events;
	const clk::time_point t_tail = clk::now();
	eng.step_to(target);
	st.us_tail += us_since(t_tail);
	// (M2) a hold no row named for hold_max_ticks ends (v1's rule: a side with no row for 1800 ticks goes by the rules)
	if (!st.open_holds.empty()) {
		for (auto it = st.open_holds.begin(); it != st.open_holds.end();) {
			if (eng.tick() - it->second.seen > st.hold_max_ticks) {
				const int32_t h_side = int32_t(it->first / 2);
				const int32_t h_half = int32_t(it->first % 2);
				const bool h_all = (st.bus_fix & BUS_ROW_HOLDS) != 0;
#ifdef LINES_V2_M2_ENGINE
				const bool h_ok = eng.end_hold(h_side, h_half, eng.tick(), h_all);
				if (JunctionCalls::log_on) {
					CallRec r;
					r.kind = CALL_END_HOLD;
					r.side = h_side;
					r.half = h_half;
					r.a = eng.tick();
					r.accepted = h_ok;
					JunctionCalls::calls_log().push_back(r);
				}
				if (h_ok) {
					st.hold_ends++;
					st.hold_end_timer++;
					it = st.open_holds.erase(it);
				} else if (!has_matching_hold(eng, h_side, h_half, eng.tick(), false)) {
					it = st.open_holds.erase(it);
				} else {
					st.holds_refused++;
					++it;
				}
#else
				JunctionCalls::end_hold(eng, h_side, h_half, eng.tick(), h_all);
				st.hold_ends++;
				st.hold_end_timer++;
				it = st.open_holds.erase(it);
#endif
			} else {
				++it;
			}
		}
	}
	// A sink's front piece is watched by the bridge and sent whenever it changed (a lane leading out: every update,
	// `sl` or its wall `ew`; a loader's: at least every 12 ticks while its items go): none for SINK_QUIET_TICKS means
	// its front stands. Held from the last observation.
	(void)orig;
	for (Line &L : eng.lines) {
		if (st.compare_only) {
			break;
		}
		if (L.end != END_SINK || !L.sink_free || L.sink_budget >= 0 || L.pieces.empty() || L.blocks.empty()) {
			continue;
		}
		const int64_t key = eng.pieces[L.pieces.front()].key;
		if (st.edge_owns(key, eng.tick())) {
			continue; // (edge flow: the bridge's runs hold it)
		}
		const bool loader_front = eng.pieces[size_t(L.pieces.front())].shape == SHAPE_LOADER;
		auto fit = st.front_seen.find(key);
		if (fit == st.front_seen.end()) {
			if (st.sink_hold_rebuild && !st.sink_guess_new && !loader_front && st.sink_confirmed_free.count(key) == 0) {
				Event e;
				e.tick = eng.tick();
				e.kind = EV_SINK;
				e.mode = 0;
				e.flags = EVF_WIRE;
				e.piece = key;
				e.pos = (Engine::sink_wall_hold && !L.blocks.empty() && L.blocks.front().place > 0 && L.blocks.front().place < GAP)
					? L.blocks.front().place : 0;
				eng.apply_now(e);
				st.sink_holds++;
				continue;
			}
			// never observed (made from a snapshot of other pieces): counted from now
			WireStats::FrontSeen fs;
			fs.tick = eng.tick();
			st.front_seen[key] = fs;
			continue;
		}
		const int64_t quiet = (!loader_front && st.sink_quiet_out > 0) ? st.sink_quiet_out : st.sink_quiet;
		if (seen_fronts.count(key) || fit->second.tick < 0 || eng.tick() - fit->second.tick <= quiet) {
			continue;
		}
		{
			Event e;
			// (quiet_after) held that many ticks after the last front read instead of at it: the engine drained on
			// meanwhile as the game may have (round 7: at the read, a stop-go queue was held up to 16 ticks early, the
			// line's other reads were then corrected against it and replayed into the redo: whole-line shifts)
			e.tick = std::max(std::min(fit->second.tick + st.quiet_after, eng.tick()), eng.tick() - int64_t(eng.held()) + 1);
			e.kind = EV_SINK;
			e.mode = 0;
			e.flags = EVF_WIRE;
			e.piece = key;
			if (!loader_front && Engine::sink_wall_hold) {
				if (fit->second.pos > 0 && fit->second.pos < GAP) {
					e.pos = fit->second.pos;
				} else if (L.sink_budget == 0 && !L.blocks.empty() && L.blocks.front().place > 0 && L.blocks.front().place < GAP) {
					e.pos = L.blocks.front().place;
				}
			}
			if (e.tick >= eng.tick() || !(Engine::scoped_events ? eng.add_event_in(e, eng.line_of_piece(e.piece)) : eng.add_event(e))) {
				e.tick = eng.tick();
				eng.apply_now(e);
			}
			st.sink_holds++;
			st.events++;
			if (st.quiet_redo) {
				fit->second.quiet_at = e.tick;
			}
		}
	}
	// Periodic bounded pruning of wire caches to prevent unbounded long-soak retention.
	if (st.sendback_n.size() > 4096) {
		for (auto it = st.sendback_n.begin(); it != st.sendback_n.end();) {
			if (!eng.uid_known(it->first)) {
				it = st.sendback_n.erase(it);
			} else {
				++it;
			}
		}
		if (st.sendback_n.size() > 4096) {
			for (auto it = st.sendback_n.begin(); it != st.sendback_n.end();) {
				if (eng.find_uid(it->first) < 0) {
					it = st.sendback_n.erase(it);
				} else {
					++it;
				}
			}
		}
	}
	if (st.edge_owned.size() > 256) {
		const int64_t exp_lim = eng.tick() - int64_t(eng.window()) - 64;
		for (auto it = st.edge_owned.begin(); it != st.edge_owned.end();) {
			if (it->second < exp_lim) {
				it = st.edge_owned.erase(it);
			} else {
				++it;
			}
		}
	}
	if (st.sink_guess.size() > 256) {
		const int64_t guess_lim = int64_t(eng.window()) + 64;
		for (auto it = st.sink_guess.begin(); it != st.sink_guess.end();) {
			if (eng.tick() - it->second > guess_lim) {
				it = st.sink_guess.erase(it);
			} else {
				++it;
			}
		}
	}
	if (st.sink_confirmed_free.size() > 1024) {
		for (auto it = st.sink_confirmed_free.begin(); it != st.sink_confirmed_free.end();) {
			const int32_t li = eng.line_of_piece(*it);
			if (li < 0 || eng.lines[size_t(li)].end != END_SINK || eng.lines[size_t(li)].pieces.empty() ||
					eng.pieces[size_t(eng.lines[size_t(li)].pieces.front())].key != *it) {
				it = st.sink_confirmed_free.erase(it);
			} else {
				++it;
			}
		}
	}
	if (st.front_seen.size() > 1024) {
		for (auto it = st.front_seen.begin(); it != st.front_seen.end();) {
			const int32_t li = eng.line_of_piece(it->first);
			if (li < 0 || eng.lines[size_t(li)].end != END_SINK || eng.lines[size_t(li)].pieces.empty() ||
					eng.pieces[size_t(eng.lines[size_t(li)].pieces.front())].key != it->first) {
				it = st.front_seen.erase(it);
			} else {
				++it;
			}
		}
	}
	if (eng.det_cfg.verify_on()) {
		std::vector<int32_t> due_sides;
		eng.collect_due_audits(eng.tick(), due_sides);
		for (int32_t si : due_sides) {
			SplitSide &S = eng.sides[size_t(si)];
			const bool has_active = (S.in_line[0] >= 0 && eng.lines[size_t(S.in_line[0])].count() > 0) ||
					(S.in_line[1] >= 0 && eng.lines[size_t(S.in_line[1])].count() > 0);
			if (has_active && S.pred.pred_mode == PMODE_UNCERTAIN) {
				if (eng.det_cfg.equiv_on() && S.pred.topo_gen == eng.topo_gen() && eng.check_visual_equivalence(S)) {
					S.pred.visually_equiv = true;
					S.pred.checks_avoided++;
					S.pred.record_diag(SDIAG_VIS_EQUIV, eng.tick());
				} else {
					S.pred.last_verify_reason = VREASON_SCHEDULED_AUDIT;
					if (S.in_key[0] >= 0) {
						push_ask_leveled(st, S.in_key[0], 2);
					}
					if (S.in_key[1] >= 0) {
						push_ask_leveled(st, S.in_key[1], 2);
					}
				}
			}
			eng.schedule_next_audit(S, eng.tick());
		}
	}
	if (eng.det_cfg.on() && !eng.bp_verify_asks_.empty()) {
		for (int64_t ask_key : eng.bp_verify_asks_) {
			push_ask_leveled(st, ask_key, 2);
		}
		eng.bp_verify_asks_.clear();
	}
	Wire::scan_temp_ttl(eng, st, false);
	st.us_total += us_since(t_start);
}

void Wire::scan_temp_ttl(const Engine &eng, WireStats &st, bool force) {
	if (st.compare_only || st.temp_ttl <= 0) {
		if (st.temp_ttl <= 0 && (!st.temp_seen.empty() || !st.temp_piece_asked.empty())) {
			st.temp_seen.clear();
			st.temp_piece_asked.clear();
			st.temp_scan_tick = -1;
			st.temp_next_due = INT64_MAX;
		}
		return;
	}
	const int64_t now = eng.tick();
	if (st.temp_scan_tick >= 0 && now < st.temp_scan_tick) {
		// Engine tick moved backwards (rewind / earlier build); reset stale future timestamps.
		st.temp_scan_tick = -1;
		st.temp_next_due = INT64_MAX;
		for (auto it = st.temp_seen.begin(); it != st.temp_seen.end();) {
			if (it->second.first_seen > now || it->second.last_asked > now) {
				it = st.temp_seen.erase(it);
			} else {
				++it;
			}
		}
		for (auto it = st.temp_piece_asked.begin(); it != st.temp_piece_asked.end();) {
			if (it->second > now) {
				it = st.temp_piece_asked.erase(it);
			} else {
				++it;
			}
		}
	}
	if (!force && st.temp_scan_tick >= 0 && now - st.temp_scan_tick < 15 && now < st.temp_next_due) {
		return;
	}
	st.temp_scan_tick = now;
	int64_t next_due = INT64_MAX;
	const uint64_t gen = ++st.temp_scan_gen;
	for (const Line &L : eng.lines) {
		if (L.blocks.empty() || L.pieces.empty()) {
			continue;
		}
		for (const Block &B : L.blocks) {
			int32_t d = B.place;
			for (int32_t k = 0; k < B.count; ++k) {
				if (k > 0) {
					d += L.items[size_t(B.start + k)].gap;
				}
				const uint64_t uid = L.items[size_t(B.start + k)].uid;
				if ((uid & PROV_TEMP) != PROV_TEMP) {
					continue;
				}
				auto tr_it = st.temp_seen.find(uid);
				if (tr_it == st.temp_seen.end()) {
					st.temp_seen.emplace(uid, WireStats::TempTrack{ now, -1, gen });
					next_due = std::min(next_due, now + st.temp_ttl);
					continue;
				}
				WireStats::TempTrack &rec = tr_it->second;
				rec.gen = gen;
				int64_t uid_due = rec.first_seen + st.temp_ttl;
				if (rec.last_asked >= 0) {
					uid_due = std::max(uid_due, rec.last_asked + st.temp_ttl);
				}
				if (now < uid_due) {
					next_due = std::min(next_due, uid_due);
					continue;
				}
				const int32_t pi = eng.piece_at(L, d);
				if (pi < 0 || size_t(pi) >= eng.pieces.size()) {
					continue;
				}
				const Piece &P = eng.pieces[size_t(pi)];
				const int32_t ask_pi = (P.shape == SHAPE_HIDDEN) ? L.pieces.front() : pi;
				if (ask_pi < 0 || size_t(ask_pi) >= eng.pieces.size()) {
					continue;
				}
				const int64_t ask_key = eng.pieces[size_t(ask_pi)].key;
				auto pit = st.temp_piece_asked.find(ask_key);
				if (pit != st.temp_piece_asked.end() && now - pit->second < st.temp_ttl) {
					next_due = std::min(next_due, pit->second + st.temp_ttl);
					continue;
				}
				push_ask_leveled(st, ask_key, 5);
				rec.last_asked = now;
				st.temp_piece_asked[ask_key] = now;
				st.temp_asks++;
				next_due = std::min(next_due, now + st.temp_ttl);
			}
		}
	}
	st.temp_next_due = next_due;
	if (!st.temp_seen.empty()) {
		for (auto it = st.temp_seen.begin(); it != st.temp_seen.end();) {
			if (it->second.gen != gen) {
				it = st.temp_seen.erase(it);
			} else {
				++it;
			}
		}
	}
	if (!st.temp_piece_asked.empty()) {
		for (auto it = st.temp_piece_asked.begin(); it != st.temp_piece_asked.end();) {
			if (eng.line_of_piece(it->first) < 0 || now - it->second >= st.temp_ttl) {
				it = st.temp_piece_asked.erase(it);
			} else {
				++it;
			}
		}
	}
}

} // namespace lines_v2
