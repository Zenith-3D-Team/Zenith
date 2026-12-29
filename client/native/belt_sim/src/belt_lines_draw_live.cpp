// BeltLinesDrawNative with --belt-playback=live (Experimental, group belt-playback): frame_snap() with the bridge's
// readings (belt_playback_live.h) beside v2's items. Which of the two draws an item goes by place, and by what each drew in
// the frame before; v2's ids are often another item's (a queue it holds one short, a row renamed), so they are only a hint.
//   - Playback draws the items it has readings of that hold at the drawn tick.
//   - One it draws for the first time takes over from the nearest v2 item drawn before, which then isn't.
//   - One that leaves the lanes read goes to v2's item on its spot if that is drawn already, else to the nearest that
//     isn't and may be; none there: playback carries it on for up to twelve ticks.
//   - v2's others: one drawn before stays, unless it comes onto the spot of one playback draws (32/256 of a tile; on a
//     lane read, where playback knows best, 56), or lies further than half a tile in on a lane read. One not drawn before
//     begins only on a lane not read, most of an item's length (56/256) from any that playback draws, and not while it
//     is that same item a little ahead or behind (each the nearest to the other). So a row of v2's that is a little off,
//     or a whole item, closes up at the edge instead of losing or doubling one.
//   - The difference in place then runs out along the belt (Store::follow).
//   - When a lane comes in or leaves, its whole row changes hands in one frame, each item to its place in the other's row:
//     nothing is carried on or slides. Both drew the same row, and one slid across it stood in another's place for as long.
//
// Order in a frame, all on the frame's thread but the chunks: live_begin() takes the messages and plans every item; v2's
// chunks, maybe on the pool, ask live_take() for each of their items, which draws those far from any lane read and holds
// back those near one; live_end() settles these with playback's, and draws both as one more chunk. A chunk writes only the
// records of its own items. Without a BeltPlaybackLive nothing here runs. GPL-3.0 like the rest of Zenith.

#include "belt_lines_draw_native.h"
#include "belt_playback_live_native.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <unordered_map>
#include <utility>

using namespace godot;

struct BeltLinesDrawNative::LiveDraw {
	std::shared_ptr<beltlive::Live> live;
	// v2's items by record: where they were in the last frame, drawn or not
	struct Edge {
		uint64_t gen = 0;
		int64_t frame = -1;
		beltlive::Spot now, before; // this frame's, the one before's
		bool covered = false;
		beltlive::Trail trail;
	};
	uint64_t epoch = 0; // the snapshots' the records belong to
	std::vector<Edge> edges;
	struct Held { // near a lane read: live_end() says who draws it
		int32_t rec = -1;
		uint64_t gen = 0;
		uint64_t uid = 0;
		int32_t kind = 0, stack = 1;
		Vector3 pos;
		bool hidden = false;
		bool before = false; // drawn the frame before
		bool astray = false; // its record is new, or was somewhere else the frame before
		bool hint = false; // playback read its id here, but can't draw it (yet)
		int8_t say = 0; // 1 v2 draws it, 2 nobody
		const beltlive::Trail *from = nullptr;
	};
	struct Part { // a chunk's
		std::vector<Held> held;
		std::vector<double> trace;
	};
	std::vector<Part> parts;
	std::vector<Held> held;
	struct Mark { // an item's place, sorted by lane
		int32_t piece = -1;
		double place = 0.0;
		int32_t i = -1;
		bool operator<(const Mark &o) const { return piece != o.piece ? piece < o.piece : place < o.place; }
	};
	std::vector<Mark> at_held, at_drawn, at_play; // at_drawn: playback's, where it draws them; at_play: where it has them
	struct Pair { // a slot and an item of `held` it may change hands with
		double cost = 0.0;
		int32_t slot = -1, h = -1;
		bool operator<(const Pair &o) const { return cost != o.cost ? cost < o.cost : slot != o.slot ? slot < o.slot : h < o.h; }
	};
	std::vector<Pair> pairs;
	std::vector<std::pair<int32_t, const beltlive::Trail *>> taken_from; // a slot, the trail it goes on from
	std::unordered_map<int32_t, beltlive::Trail> trails;
	std::vector<beltlive::Trail> was; // those v2 drew near the edge in the last frame
	std::vector<Mark> at_was;
	bool drew = false; // anything near the lanes read in the last frame, by either
	bool trace = false;
	std::vector<double> traced; // the last frame's: uid, kind, x, z, who, lane key, place an item
	std::vector<int32_t> us, us_own; // the last frames' times, a ring
	size_t us_at = 0;
	int64_t t_begin = 0, own = 0;
	std::vector<beltlive::Msg> msgs;
	std::shared_ptr<const beltlive::Net> net; // the frame's
};

namespace {
constexpr size_t TIMES = 1200;
constexpr double SAME = 32.0; // nearer than this it is one item (two on a lane are never nearer than 64)
constexpr double APART = 56.0; // and from here on it is another
constexpr double NEAR = 128.0; // as far off as v2 may be when an item changes hands, if its id says so too
constexpr double NEAR_ANY = 48.0; // and whatever its id (99 of 100 are within 32)
constexpr double INSIDE = 128.0; // how far in on a lane read v2 draws an item playback doesn't have
constexpr double PART = 256.0;

int64_t live_now_us() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
} // namespace

void BeltLinesDrawNative::set_playback_live(const Ref<RefCounted> &source) {
	const Ref<BeltPlaybackLive> from = source;
	std::lock_guard<std::mutex> lk(tables_mx_);
	live_.reset();
	if (from.is_valid()) {
		live_ = std::make_shared<LiveDraw>();
		live_->live = from->live();
	}
	topo_gen_++; // (the next snapshot has, or no longer has, the map)
}

void BeltLinesDrawNative::set_live_trace(bool on) {
	if (live_) {
		live_->trace = on;
	}
}

// `rect` (x0, z0, x1, z1 in tiles): only the rows in it.
PackedFloat64Array BeltLinesDrawNative::live_trace(const PackedFloat64Array &rect) const {
	PackedFloat64Array out;
	if (live_ && rect.size() == 4) {
		std::vector<double> in;
		for (size_t i = 0; i + 7 <= live_->traced.size(); i += 7) {
			const double *r = &live_->traced[i];
			if (r[2] >= rect[0] && r[2] <= rect[2] && r[3] >= rect[1] && r[3] <= rect[3]) {
				in.insert(in.end(), r, r + 7);
			}
		}
		out.resize(int64_t(in.size()));
		std::copy(in.begin(), in.end(), out.ptrw());
	} else if (live_) {
		out.resize(int64_t(live_->traced.size()));
		std::copy(live_->traced.begin(), live_->traced.end(), out.ptrw());
	}
	return out;
}

PackedInt64Array BeltLinesDrawNative::live_covered() const {
	PackedInt64Array out;
	if (live_) {
		for (const beltlive::Store::Lane &l : live_->live->store.lanes) {
			if (l.key >= 0 && l.covered) {
				out.push_back(l.key);
			}
		}
	}
	return out;
}

// Belt v2's lanes and joins for playback, under the tables' lock by the thread that publishes the snapshot.
std::shared_ptr<const beltlive::Net> BeltLinesDrawNative::build_live_net_locked() {
	static std::atomic<uint64_t> gens{ 0 };
	const lines_v2::Engine &E = *eng_;
	auto net = std::make_shared<beltlive::Net>();
	const size_t n = E.pieces.size();
	net->gen = ++gens;
	net->key.resize(n);
	net->length.resize(n);
	net->speed.resize(n);
	net->line.assign(n, -1);
	net->splitter.assign(n, 0);
	net->by_key.reserve(n);
	std::vector<beltlive::Net::Link> links;
	links.reserve(n + n / 4);
	auto whole = [&](int32_t piece) { return E.pieces[size_t(piece)].length; };
	auto line_ok = [&](int32_t li) { return li >= 0 && size_t(li) < E.lines.size() && !E.lines[size_t(li)].pieces.empty(); };
	for (size_t i = 0; i < n; ++i) {
		const lines_v2::Piece &P = E.pieces[i];
		net->key[i] = P.key;
		net->length[i] = std::max(1, P.length);
		net->speed[i] = P.speed;
	}
	for (size_t li = 0; li < E.lines.size(); ++li) {
		const lines_v2::Line &L = E.lines[li];
		for (size_t q = 0; q < L.pieces.size(); ++q) {
			const int32_t p = L.pieces[q];
			net->line[size_t(p)] = int32_t(li);
			net->by_key.emplace(E.pieces[size_t(p)].key, p);
			if (q > 0) {
				links.push_back({ p, L.pieces[q - 1], whole(L.pieces[q - 1]) });
			}
		}
		if (!L.pieces.empty() && line_ok(L.next_line)) {
			const int32_t to = E.lines[size_t(L.next_line)].pieces.back();
			links.push_back({ L.pieces.front(), to, whole(to) });
		}
	}
	for (const lines_v2::SplitSide &S : E.sides) {
		for (int h = 0; h < 2; ++h) {
			if (!line_ok(S.in_line[h])) {
				continue;
			}
			const int32_t in = E.lines[size_t(S.in_line[h])].pieces.front();
			net->splitter[size_t(in)] = 1;
			for (int o = 0; o < 2; ++o) {
				if (line_ok(S.out_line[o])) {
					// (An item is read at an output's very start, its input's front lying 51/256 further on in space:
					// not v2's SPLIT_IN, which counts that off.)
					const int32_t out = E.lines[size_t(S.out_line[o])].pieces.back();
					net->splitter[size_t(out)] = 2;
					links.push_back({ in, out, whole(out) });
				}
			}
		}
	}
	for (const lines_v2::SideJoin &J : E.joins) {
		if (line_ok(J.side_line) && J.main_piece >= 0 && size_t(J.main_piece) < n) {
			const int32_t side = E.lines[size_t(J.side_line)].pieces.front();
			links.push_back({ side, J.main_piece, std::min(std::max(0, J.n), whole(J.main_piece)) });
		}
	}
	net->link(links);
	return net;
}

void BeltLinesDrawNative::live_begin(const EvalSnap &snap, double drawn, size_t chunks, int64_t t_start) {
	LiveDraw &L = *live_;
	L.t_begin = t_start;
	const int64_t t0 = live_now_us();
	L.live->inbox.take(L.msgs);
	beltlive::Store &S = L.live->store;
	S.take(L.msgs);
	L.net = snap.topo ? snap.topo->net : nullptr;
	S.begin(drawn, L.net.get());
	if (L.epoch != snap.epoch) {
		L.epoch = snap.epoch;
		L.edges.clear();
	}
	if (L.edges.size() < size_t(snap.max_rec_idx)) {
		L.edges.resize(size_t(snap.max_rec_idx));
	}
	L.parts.resize(chunks + 1);
	for (LiveDraw::Part &p : L.parts) {
		p.held.clear();
		p.trace.clear();
	}
	L.own = live_now_us() - t0;
}

// Whether v2 draws this item of its here and now, and where; a chunk's. Not: it is held for live_end(), or nobody's.
bool BeltLinesDrawNative::live_take(int c, const EvalSnap &snap, const GeoSnap *gsnap, float height, const SnapItem &it, int32_t kind, int32_t stack,
		double drawn, int32_t line, double place, Vector3 &pos, bool &hidden) {
	LiveDraw &L = *live_;
	beltlive::Store &S = L.live->store;
	const beltlive::Net *net = L.net.get();
	const TopoSnap *topo = snap.topo.get();
	if (net == nullptr || topo == nullptr) {
		return true;
	}
	// its lane, and its place on it (between two lines: where it was at the tick before, moved on)
	auto on_lane = [&](int32_t li, double at) {
		beltlive::Spot s;
		if (li < 0 || size_t(li) >= topo->lines.size()) {
			return s;
		}
		const TopoLine &T = topo->lines[size_t(li)];
		const int32_t q = piece_at_topo(*topo, T, int32_t(std::floor(at)));
		if (q < 0) {
			return s;
		}
		const SnapPiece &P = topo->pieces[size_t(T.p_off + uint32_t(q))];
		if (P.piece_id >= 0 && size_t(P.piece_id) < net->size() && net->line[size_t(P.piece_id)] == li) { // (else a ghost's)
			s.piece = P.piece_id;
			s.place = at - P.off;
		}
		return s;
	};
	auto spot_at = [&](double t) {
		int32_t li = -1, p0 = 0, p1 = 0;
		double at = -1.0;
		const Entry *e0 = nullptr, *e1 = nullptr;
		if (!eval_item_place_snap(snap, it, t, li, at, e0, e1, p0, p1)) {
			return beltlive::Spot();
		}
		if (at < 0.0 && li >= 0 && size_t(li) < topo->lines.size()) {
			at = std::max(0.0, double(p0) - topo->lines[size_t(li)].speed * (t - std::floor(t)));
		}
		return on_lane(li, at);
	};
	const beltlive::Spot now = place >= 0.0 ? on_lane(line, place) : spot_at(drawn);
	const bool covered = S.covered(now.piece);

	const uint64_t uid = it.uid_at(int64_t(std::floor(drawn)));
	LiveDraw::Edge &e = L.edges[size_t(it.rec_idx)];
	const bool seen = e.gen == it.rec_gen && e.frame == S.frame - 1;
	if (!seen) {
		e = LiveDraw::Edge();
		e.gen = it.rec_gen;
		e.now = now;
		e.covered = covered;
	}
	e.frame = S.frame;
	e.before = e.now;
	e.now = now;
	const bool drawn_before = seen && S.fresh(e.trail), out = seen && e.covered && !covered;
	auto went_on = [&]() { // no further than an item goes from frame to frame
		if (now.piece < 0 || e.before.piece < 0) {
			return false;
		}
		double way = e.before.place - now.place;
		return (e.before.piece == now.piece || S.ways.distance(e.before, now, way)) &&
				std::fabs(way) <= SAME + std::max(0.0, S.drawn - S.drawn_before) * double(net->speed[size_t(now.piece)]);
	};
	e.covered = covered;

	bool hint = false;
	if (covered && (uid & lines_v2::PROVISIONAL) == 0) {
		const int32_t si = S.find(int64_t(uint32_t(uid)));
		if (si >= 0) {
			const beltlive::Slot &s = S.slots[size_t(si)];
			double off = 0.0;
			hint = S.plan_of(s) == beltlive::PLAN_NO_KIND ||
					(S.plan_of(s) == beltlive::PLAN_SOON && S.ways.distance(now, s.now, off) && std::fabs(off) <= PART);
		}
	}
	if (S.zone(now.piece) || (covered ? drawn_before || hint : out)) {
		LiveDraw::Held h;
		h.rec = it.rec_idx;
		h.gen = it.rec_gen;
		h.uid = uid;
		h.kind = kind;
		h.stack = stack;
		h.pos = pos;
		h.hidden = hidden;
		h.before = drawn_before;
		h.astray = !seen || !went_on();
		h.hint = hint;
		L.parts[size_t(c)].held.push_back(h);
		return false;
	}
	if (covered) {
		return false;
	}
	const beltlive::Store::Shift s = S.follow(e.trail, nullptr, now, e.before, S.ways);
	if (s.moved) {
		live_point(gsnap, *net, s.at, height, pos, hidden);
	}
	if (L.trace) {
		std::vector<double> &t = L.parts[size_t(c)].trace;
		const double row[] = { double(uid), double(kind), double(pos.x), double(pos.z), 2.0,
			now.piece >= 0 ? double(net->key[size_t(now.piece)]) : -1.0, hidden ? -1.0 : now.place };
		t.insert(t.end(), row, row + 7);
	}
	return true;
}

// Who draws each item near the lanes read (the rules at the top of this file).
void BeltLinesDrawNative::live_settle() {
	LiveDraw &L = *live_;
	beltlive::Store &S = L.live->store;
	const beltlive::Net &net = *L.net;
	using beltlive::Slot;
	using beltlive::Spot;
	L.held.clear();
	for (LiveDraw::Part &p : L.parts) {
		L.held.insert(L.held.end(), p.held.begin(), p.held.end());
	}
	L.at_held.clear();
	L.at_drawn.clear();
	L.taken_from.clear();
	L.pairs.clear();
	auto edge = [&](int32_t h) -> LiveDraw::Edge & { return L.edges[size_t(L.held[size_t(h)].rec)]; };
	for (size_t i = 0; i < L.held.size(); ++i) {
		const Spot &s = edge(int32_t(i)).now;
		L.at_held.push_back({ s.piece, s.place, int32_t(i) });
	}
	std::sort(L.at_held.begin(), L.at_held.end());
	// each of a sorted list within `reach` of a spot, on its lane and the ones beside it: see(i, how far)
	auto around = [&](const std::vector<LiveDraw::Mark> &v, const Spot &s, double reach, auto &&see) {
		if (s.piece < 0) {
			return;
		}
		auto on = [&](int32_t piece, double from, double to, double at, double sign, double more) {
			for (auto it = std::lower_bound(v.begin(), v.end(), LiveDraw::Mark{ piece, from, -1 });
					it != v.end() && it->piece == piece && it->place <= to; ++it) {
				see(it->i, std::fabs(more + sign * (it->place - at)));
			}
		};
		on(s.piece, s.place - reach, s.place + reach, s.place, 1.0, 0.0);
		const size_t p = size_t(s.piece);
		if (s.place < reach) {
			for (uint32_t i = net.next_at[p]; i < net.next_at[p + 1]; ++i) {
				const double e = net.next_entry[i];
				on(net.next[i], e - (reach - s.place), e, e, -1.0, s.place);
			}
		}
		for (uint32_t i = net.prev_at[p]; i < net.prev_at[p + 1]; ++i) {
			const double in = std::max(0.0, double(net.prev_entry[i]) - s.place);
			if (in < reach) {
				on(net.prev[i], 0.0, reach - in, 0.0, 1.0, in);
			}
		}
	};
	// v2 renames items, whole rows at once: such a one was drawn before if one was where it is now, and goes on from it
	L.at_was.clear();
	for (size_t i = 0; i < L.was.size(); ++i) {
		const Spot s = S.where(L.was[i]);
		L.at_was.push_back({ s.piece, s.place, int32_t(i) });
	}
	std::sort(L.at_was.begin(), L.at_was.end());
	for (size_t i = 0; i < L.held.size(); ++i) {
		if (!L.held[i].astray) {
			continue;
		}
		LiveDraw::Edge &e = edge(int32_t(i));
		int32_t was = -1;
		double best = NEAR_ANY;
		around(L.at_was, e.now, NEAR_ANY, [&](int32_t w, double dist) {
			if (dist < best) {
				was = w;
				best = dist;
			}
		});
		e.before = e.now;
		e.trail = was >= 0 ? L.was[size_t(was)] : beltlive::Trail();
		L.held[i].before = S.fresh(e.trail);
	}
	// Playback's near the edge, where it has them; whether item h of v2's has none of them nearer than `si`, `dist` away.
	L.at_play.clear();
	for (int32_t si : S.active) {
		const Slot &s = S.slots[size_t(si)];
		if ((s.plan == beltlive::PLAN_DRAW || s.plan == beltlive::PLAN_MAYBE) && S.zone(s.now.piece)) {
			L.at_play.push_back({ s.now.piece, s.now.place, si });
		}
	}
	std::sort(L.at_play.begin(), L.at_play.end());
	auto its_nearest = [&](int32_t h, int32_t si, double dist) {
		bool is = true;
		around(L.at_play, edge(h).now, dist, [&](int32_t o, double d) { is = is && (o == si || d >= dist); });
		return is;
	};
	auto within = [&](const std::vector<LiveDraw::Mark> &v, const Spot &s, double reach) {
		bool any = false;
		around(v, s, reach, [&](int32_t, double dist) { any = any || dist < reach; });
		return any;
	};
	auto by_edge = [&](const Spot &s) { // on a lane read: near an end where one that isn't goes on
		const size_t p = size_t(s.piece);
		if (s.place < INSIDE) {
			for (uint32_t i = net.next_at[p]; i < net.next_at[p + 1]; ++i) {
				if (!S.covered(net.next[i])) {
					return true;
				}
			}
		}
		for (uint32_t i = net.prev_at[p]; i < net.prev_at[p + 1]; ++i) {
			if (!S.covered(net.prev[i]) && double(net.prev_entry[i]) - s.place < INSIDE) {
				return true;
			}
		}
		return false;
	};
	// Playback's items that change hands now. `begins`: drawn for the first time, from an item v2 drew. Else it leaves
	// the lanes read, or they aren't read any more: to an item v2 didn't draw and may (else it would show for one frame), if
	// it hasn't one on the spot already.
	auto may = [&](int32_t si, const Spot &at, bool begins) {
		Slot &s = S.slots[size_t(si)];
		bool there = false;
		const size_t from = L.pairs.size();
		around(L.at_held, at, NEAR, [&](int32_t h, double dist) {
			const LiveDraw::Held &o = L.held[size_t(h)];
			const bool id = s.uid == int64_t(uint32_t(o.uid));
			const LiveDraw::Edge &e = edge(h);
			if (!begins && !o.before && e.covered && !o.hint && !by_edge(e.now)) {
				return;
			}
			if (!begins && o.before) {
				there = there || dist < SAME;
			} else if (o.before == begins && (id || dist <= NEAR_ANY || (!begins && its_nearest(h, si, dist)))) {
				L.pairs.push_back({ dist + (s.kind == o.kind ? 0.0 : 1024.0) - (id ? 4.0 : 0.0), si, h });
			}
		});
		if (there) {
			L.pairs.resize(from);
			s.given = true;
		}
	};
	for (size_t i = 0; i < S.slots.size(); ++i) {
		Slot &s = S.slots[i];
		const beltlive::Plan plan = S.plan_of(s);
		const bool fresh = S.fresh(s.trail);
		if (plan != beltlive::PLAN_DRAW && plan != beltlive::PLAN_MAYBE) {
			if (fresh) {
				may(int32_t(i), S.where(s.trail), false);
			}
		} else if (plan == beltlive::PLAN_DRAW || S.covered(s.now.piece)) {
			if (!fresh) {
				may(int32_t(i), s.now, true);
			}
		} else if (S.steady && !fresh) {
			s.given = true; // (v2's already)
		} else {
			may(int32_t(i), s.now, false);
		}
	}
	std::sort(L.pairs.begin(), L.pairs.end()); // (the nearest first)
	for (const LiveDraw::Pair &p : L.pairs) {
		Slot &s = S.slots[size_t(p.slot)];
		LiveDraw::Held &o = L.held[size_t(p.h)];
		if (o.say != 0 || s.changed == S.frame) {
			continue;
		}
		s.changed = S.frame;
		if (o.before) {
			o.say = 2;
			if (!S.turned(s.now.piece)) {
				L.taken_from.emplace_back(p.slot, &edge(p.h).trail);
			}
		} else {
			o.say = 1;
			o.from = S.turned(edge(p.h).now.piece) ? nullptr : &s.trail;
			s.given = true;
		}
	}
	// Where playback draws its own
	L.trails.clear();
	for (const auto &[si, from] : L.taken_from) {
		L.trails[si] = *from;
	}
	for (int32_t si : S.active) {
		const Slot &s = S.slots[size_t(si)];
		if ((s.plan == beltlive::PLAN_DRAW || s.plan == beltlive::PLAN_MAYBE) && !s.given) {
			auto from = L.trails.find(si);
			const Spot at = from != L.trails.end() ? S.where(from->second) : S.drawn_at(s.trail, s.now);
			L.at_drawn.push_back({ at.piece, at.place, si });
		}
	}
	std::sort(L.at_drawn.begin(), L.at_drawn.end());
	// v2's not drawn yet that are one of playback's, by place: the nearest to it, and it to them
	for (const LiveDraw::Mark &m : L.at_play) {
		if (S.slots[size_t(m.i)].given) {
			continue;
		}
		int32_t near = -1;
		double best = NEAR;
		around(L.at_held, Spot{ m.piece, m.place }, NEAR, [&](int32_t h, double dist) {
			const LiveDraw::Held &o = L.held[size_t(h)];
			if (!o.before && o.say != 1 && dist < best) {
				near = h;
				best = dist;
			}
		});
		if (near >= 0 && L.held[size_t(near)].say == 0 && its_nearest(near, m.i, best)) {
			L.held[size_t(near)].say = 2;
		}
	}
	// v2's others. `anew`: nothing was drawn a frame ago to go on from, by either (another place, or the clock jumped)
	const bool anew = !S.steady || !L.drew;
	for (size_t i = 0; i < L.held.size(); ++i) {
		LiveDraw::Held &o = L.held[i];
		const LiveDraw::Edge &e = edge(int32_t(i));
		if (o.say != 0) {
			continue;
		}
		const bool may_be = !e.covered || o.hint || ((o.before || anew) && by_edge(e.now));
		const double reach = o.before && (!e.covered || o.hint) ? SAME : APART;
		o.say = may_be && !within(L.at_drawn, S.drawn_at(e.trail, e.now), reach) ? 1 : 2;
	}
}

// Where a place on a lane is drawn, on v2's own shape of it.
bool BeltLinesDrawNative::live_point(const GeoSnap *gsnap, const beltlive::Net &net, const beltlive::Spot &s, float height, Vector3 &pos,
		bool &hidden) {
	if (s.piece < 0 || gsnap == nullptr || size_t(s.piece) >= gsnap->geo.size() || !gsnap->geo[size_t(s.piece)].has) {
		return false;
	}
	const Geo &g = gsnap->geo[size_t(s.piece)];
	hidden = g.hidden;
	const double f = std::min(std::max(s.place / double(net.length[size_t(s.piece)]), 0.0), 1.0) * double(g.n - 1);
	const int i = std::min(int(f), g.n - 2);
	const float w = float(f - i);
	pos = Vector3(g.x[i] + (g.x[i + 1] - g.x[i]) * w, height, g.z[i] + (g.z[i + 1] - g.z[i]) * w);
	return true;
}

// v2's items held back and playback's own, as the chunk after v2's.
void BeltLinesDrawNative::live_end(const GeoSnap *gsnap, const FrameCfg &cfg, size_t c) {
	LiveDraw &L = *live_;
	const int64_t t0 = live_now_us();
	beltlive::Store &S = L.live->store;
	beltlive::Stats &st = S.stats;
	std::vector<double> &trace = L.parts[c].trace;
	Chunk &ch = chunks_[c];
	for (Chunk::Out &o : ch.outs) {
		o.data.clear();
		o.n = 0;
	}
	ch.frees.clear();
	ch.drawn = 0;
	st.drawn_v2 = 0;
	for (size_t i = 0; i < c; ++i) {
		st.drawn_v2 += chunks_[i].drawn;
	}
	if (L.net == nullptr) {
		L.own += live_now_us() - t0;
		return;
	}
	live_settle();
	auto put = [&](int64_t uid, int32_t kind, int32_t stack, const Vector3 &pos) {
		KindInfo ki;
		if (cfg.kinds) {
			auto kit = cfg.kinds->find(kind);
			if (kit != cfg.kinds->end()) {
				ki = kit->second;
			}
		}
		const int64_t var = ki.variants > 1 ? beltn::lattice_variant(uid, 0, ki.variants) : 0;
		const int64_t key = int64_t(kind) + var * VARIANT_STEP;
		Chunk::Out *out = nullptr;
		for (Chunk::Out &o : ch.outs) {
			out = o.key == key ? &o : out;
		}
		if (out == nullptr) {
			ch.outs.emplace_back();
			out = &ch.outs.back();
			out->key = key;
		}
		put_item(uid, var, stack, ki, pos, out->data, out->n, out->lo, out->hi);
		ch.drawn++;
	};
	auto note = [&](double uid, int32_t kind, const Vector3 &pos, double who, const beltlive::Spot &at, bool hidden) {
		if (L.trace) {
			const double row[] = { uid, double(kind), double(pos.x), double(pos.z), who, double(L.net->key[size_t(at.piece)]),
				hidden ? -1.0 : at.place };
			trace.insert(trace.end(), row, row + 7);
		}
	};
	L.was.clear();
	// (Playback's first: its trails are what v2's take over from and the other way round, and each is written once.)
	for (LiveDraw::Held &h : L.held) {
		if (h.say != 1) {
			continue;
		}
		LiveDraw::Edge &e = L.edges[size_t(h.rec)];
		const beltlive::Store::Shift s = S.follow(e.trail, h.from, e.now, e.before, S.ways);
		S.count(s);
		if (s.moved) {
			live_point(gsnap, *L.net, s.at, cfg.height, h.pos, h.hidden);
		}
		L.was.push_back(e.trail);
		note(double(h.uid), h.kind, h.pos, e.covered ? 3.0 : 2.0, s.at, h.hidden);
		if (!h.hidden) {
			st.edge_v2 += e.covered ? 1 : 0;
			put(int64_t(h.uid), h.kind, h.stack, h.pos);
		}
	}
	st.drawn_v2 += ch.drawn;
	const int64_t v2_held = ch.drawn;
	for (int32_t si : S.active) {
		beltlive::Slot &s = S.slots[size_t(si)];
		if ((s.plan != beltlive::PLAN_DRAW && s.plan != beltlive::PLAN_MAYBE) || s.given) {
			continue;
		}
		auto from = L.trails.find(si);
		const beltlive::Store::Shift at = S.follow(s.trail, from != L.trails.end() ? &from->second : nullptr, s.now,
				S.spot(s.move, S.drawn_before), S.ways);
		S.count(at);
		st.carried += s.carried ? 1 : 0;
		const int32_t line = L.net->line[size_t(at.at.piece)];
		Vector3 pos;
		bool hidden = false;
		if (line < 0 || size_t(line) >= snap_drawn_.size() || !snap_drawn_[size_t(line)] ||
				!live_point(gsnap, *L.net, at.at, cfg.height, pos, hidden)) {
			continue; // (its line is out of view, as v2's items on it)
		}
		note(double(s.uid), s.kind, pos, 1.0, at.at, hidden);
		if (!hidden) {
			put(s.uid, s.kind, s.stack, pos);
		}
	}
	st.drawn = ch.drawn - v2_held;
	L.drew = ch.drawn > 0;
	L.traced.clear();
	for (LiveDraw::Part &p : L.parts) {
		L.traced.insert(L.traced.end(), p.trace.begin(), p.trace.end());
	}
	L.own += live_now_us() - t0;
}

// The frame's time, once it is over; the counts copied out for the main thread.
void BeltLinesDrawNative::live_done() {
	LiveDraw &L = *live_;
	beltlive::Stats &st = L.live->store.stats;
	st.frames++;
	const int32_t us = int32_t(live_now_us() - L.t_begin);
	if (L.us.size() < TIMES) {
		L.us.push_back(us);
		L.us_own.push_back(int32_t(L.own));
	} else {
		L.us[L.us_at] = us;
		L.us_own[L.us_at] = int32_t(L.own);
	}
	L.us_at = (L.us_at + 1) % TIMES;
	if (st.frames % 60 == 0) {
		std::vector<int32_t> a = L.us, b = L.us_own;
		std::sort(a.begin(), a.end());
		std::sort(b.begin(), b.end());
		st.us_median = a[a.size() / 2];
		st.us_p99 = a[(a.size() - 1) * 99 / 100];
		st.us_max = a.back();
		st.us_live_median = b[b.size() / 2];
	}
	std::lock_guard<std::mutex> lk(L.live->stats_mx);
	L.live->stats = st;
}
