// BeltLinesNative: see belt_lines_native.h. GPL-3.0 like the rest of Zenith.

#include "belt_lines_native.h"
#include "belt_lane_router_native.h"
#include "belt_lines_draw_native.h"
#include "lines_v2_wire_calls.h"
#include "native_sampler.h"
#include "wire_count.h"

#include <cmath>
#include <algorithm>
#include <chrono>
#include <cstring>
#include <limits>

#ifdef _WIN32
// (round 14, --belt-v2-worker-priority) only these two, not <windows.h> (its macros clash with godot-cpp's names)
extern "C" __declspec(dllimport) void *__stdcall GetCurrentThread();
extern "C" __declspec(dllimport) int __stdcall SetThreadPriority(void *thread, int priority);
#endif

#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace {

void tally_obs_vec(const std::vector<int64_t> &out, int64_t tally[13], std::vector<int64_t> &diff,
		std::vector<int64_t> *same_checks = nullptr) {
	for (size_t i = 0; i + 4 < out.size(); i += 5) {
		const int64_t typ = out[i];
		const int64_t outcome = out[i + 3];
		tally[0] += out[i + 4];
		if (typ == lines_v2::OBS_HRUN) {
			continue; // Tallied separately via record_hrun_outcomes / gre_q_.
		}
		if (typ == lines_v2::OBS_CHECK) {
			tally[1]++;
			if (outcome == lines_v2::OUT_DIFFER) {
				tally[2]++;
				diff.push_back(out[i + 1]);
				diff.push_back(out[i + 2]);
			} else if (outcome == lines_v2::OUT_SAME && same_checks) {
				same_checks->push_back(out[i + 1]);
				same_checks->push_back(out[i + 2]);
			}
			continue;
		}
		switch (outcome) {
			case lines_v2::OUT_SAME:    tally[3]++; break;
			case lines_v2::OUT_PORT:    tally[4]++; break;
			case lines_v2::OUT_SHIFT:   tally[5]++; break;
			case lines_v2::OUT_WHOLE:   tally[6]++; break;
			case lines_v2::OUT_STALE:   tally[7]++; break;
			case lines_v2::OUT_FATE:    tally[8]++; break;
			case lines_v2::OUT_HOLD:    tally[9]++; break;
			case lines_v2::OUT_RELABEL: tally[10]++; break;
			case lines_v2::OUT_BACK:    tally[11]++; break;
			default:                    tally[12]++; break;
		}
	}
}

static std::pair<int64_t, int64_t> pop_pu_for_pc(
		std::unordered_map<int64_t, std::deque<std::pair<int64_t, int64_t>>> &ids,
		int64_t key, int64_t count, int64_t front, int64_t back,
		std::unordered_map<int64_t, int32_t> &pc_total,
		std::unordered_map<int64_t, int32_t> &pc_packed,
		bool fifo_mode) {
	const auto tot_it = pc_total.find(key);
	const auto pk_it = pc_packed.find(key);
	const int32_t tot_rem = tot_it == pc_total.end() ? 0 : tot_it->second;
	const int32_t pk_rem = pk_it == pc_packed.end() ? 0 : pk_it->second;
	const bool is_packed = (count >= 2 && (back - front) == (count - 1) * lines_v2::GAP);
	if (tot_it != pc_total.end() && tot_it->second > 0) {
		tot_it->second--;
	}
	if (is_packed && pk_it != pc_packed.end() && pk_it->second > 0) {
		pk_it->second--;
	}
	auto it = ids.find(key);
	if (it == ids.end() || it->second.empty()) {
		return { 0, 0 };
	}
	if (!fifo_mode) {
		return it->second.back();
	}
	auto &q = it->second;
	const int32_t qn = int32_t(q.size());
	if (qn == tot_rem || (qn == pk_rem && is_packed) ||
			(qn != pk_rem && count > 0)) {
		const auto val = q.front();
		q.pop_front();
		return val;
	}
	return { 0, 0 };
}

} // namespace

using namespace godot;
using namespace lines_v2;

int BeltLinesNative::build(const PackedInt64Array &pieces, const PackedInt64Array &items, int64_t tick) {
	sync();
	std::vector<Piece> ps;
	for (int64_t i = 0; i + 5 < pieces.size(); i += 6) {
		Piece p;
		p.key = pieces[i];
		p.length = int32_t(pieces[i + 1]);
		p.speed = int32_t(pieces[i + 2]);
		p.next_key = pieces[i + 3];
		p.end = uint8_t(pieces[i + 4]);
		p.shape = uint8_t(pieces[i + 5]);
		ps.push_back(p);
	}
	std::vector<SnapItem> its;
	for (int64_t i = 0; i + 4 < items.size(); i += 5) {
		SnapItem s;
		s.piece = items[i];
		s.pos = int32_t(items[i + 1]);
		s.uid = uint64_t(items[i + 2]);
		s.kind = int32_t(items[i + 3]);
		s.stack = int32_t(items[i + 4]);
		its.push_back(s);
	}
	eng.build(ps, its, tick);
	done_tick_.store(eng.tick(), std::memory_order_release);
	return int(eng.lines.size());
}

void BeltLinesNative::set_window(int w) { sync(); eng.set_window(w); }
void BeltLinesNative::set_sleep(bool on) { sync(); eng.set_sleep(on); }
void BeltLinesNative::set_scoped_replay(bool on) { sync(); eng.set_scoped_replay(on); }
int BeltLinesNative::window() const { sync(); return eng.window(); }
int64_t BeltLinesNative::tick() const { sync(); return eng.tick(); }

bool BeltLinesNative::put(int64_t tick, int64_t piece, int pos, int64_t uid, int kind, int stack, int64_t spoil_tick) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_PUT;
	e.piece = piece;
	e.pos = pos;
	e.uid = uint64_t(uid);
	e.item_kind = kind;
	e.stack = stack;
	e.spoil_tick = spoil_tick;
	return eng.add_event(e);
}

// (--belt-v2-hand-puts=once) An inserter's put from `ie`: as put(), but not when the item is on the line already
// (EV_PUT PUT_ONCE, checked when the event is applied, so also on a replay after a read placed it).
bool BeltLinesNative::put_once(int64_t tick, int64_t piece, int pos, int64_t uid, int kind, int stack, int64_t spoil_tick) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_PUT;
	e.mode = PUT_ONCE;
	e.piece = piece;
	e.pos = pos;
	e.uid = uint64_t(uid);
	e.item_kind = kind;
	e.stack = stack;
	e.spoil_tick = spoil_tick;
	return eng.add_event(e);
}

bool BeltLinesNative::set_piece_stopped(int64_t tick, int64_t piece, bool stopped) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_STOP;
	e.piece = piece;
	e.amount = stopped ? 1 : 0;
	wst.stand_stops.insert(piece);
	return eng.add_event(e);
}

bool BeltLinesNative::piece_stopped(int64_t piece) const {
	sync();
	const int32_t pi = eng.piece_index(piece);
	return pi >= 0 && eng.pieces[size_t(pi)].stopped;
}

void BeltLinesNative::set_spoil_protos(const PackedInt64Array &flat) {
	sync();
	std::unordered_map<int32_t, SpoilProto> m;
	for (int64_t i = 0; i + 3 < flat.size(); i += 4) {
		const int32_t id = int32_t(flat[i]);
		if (id <= 0) {
			continue;
		}
		SpoilProto sp;
		sp.result = int32_t(flat[i + 1]);
		sp.trigger = flat[i + 2] != 0;
		sp.next_ticks = int32_t(flat[i + 3]);
		m[id] = sp;
	}
	eng.set_spoil_protos(m);
}

void BeltLinesNative::schedule_stops(int64_t tick, Object *router_obj, bool async_on) {
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	if (rt == nullptr) {
		return;
	}
	const std::vector<int64_t> &ops = rt->stop_ops_vec();
	if (ops.empty()) {
		return;
	}
	std::vector<int64_t> flat;
	for (size_t i = 0; i + 1 < ops.size(); i += 2) {
		const int64_t unit = ops[i];
		const int64_t val = ops[i + 1];
		for (int64_t l = 1; l <= 8; ++l) {
			const int64_t key = unit * 8 + l;
			if (rt->has_v2(key)) {
				flat.push_back(9);
				flat.push_back(tick);
				flat.push_back(key);
				flat.push_back(val);
				flat.push_back(0);
				flat.push_back(0);
				flat.push_back(0);
				flat.push_back(0);
			}
		}
	}
	if (flat.empty()) {
		return;
	}
	if (async_on) {
		schedule_async_raw(flat, std::vector<int64_t>(), false, false);
	} else {
		sync();
		schedule_now(flat.data(), int64_t(flat.size()), true);
		done_tick_.store(eng.tick(), std::memory_order_release);
	}
}

// (the adapter's drill schedule, --belt-v2-drill-puts) Events in one call, 8 ints each: [type, tick, piece, pos, uid,
// kind, stack, uid2]; type 0 a drill's put by the game's rules (EV_PUT PUT_RULE, through the rewind window when it is
// stamped before the engine's tick; dropped when further back than the window holds), 1 uid renamed uid2 (EV_RENAME),
// 2 uid taken (EV_TAKE): those two on the engine's tick (no rewind: a rename moves nothing, a check's miss is late
// already); 3 (--belt-v2-drill-fix=place) the check of our put uid named the game's uid2 at pos on its tick (EV_NAMED on
// that tick, through the rewind window or ahead: renamed when ours is there, else uid2 put there instead).
// Returns the puts dropped.
int BeltLinesNative::schedule(const PackedInt64Array &flat) {
	sync();
	const int dropped = schedule_now(flat.ptr(), flat.size());
	done_tick_.store(eng.tick(), std::memory_order_release);
	return dropped;
}

static bool sched_has_ef(const std::vector<int64_t> &flat) {
	for (size_t i = 0; i + 8 <= flat.size(); i += 8) {
		if (flat[i] == 8) {
			return true;
		}
	}
	return false;
}

// Background simulation-tick events (game tick k, ~12-14 ticks ahead of the drawn tick) that do not need an
// immediate full-bus capture_from on a standalone flush job (captured on the next bs update <= 6 ticks later):
// 5 = inserter hand put_once, 7 = inserter hand take_hand, 8 = edge flow EV_SINK, 9 = circuit/freeze EV_STOP.
// Player immediate actions (3 EV_NAMED, 4 Z-drop put/standin, 6 F-pickup take) still capture immediately.
static bool sched_is_bg_only(const std::vector<int64_t> &flat) {
	if (flat.size() < 8) {
		return false;
	}
	for (size_t i = 0; i + 8 <= flat.size(); i += 8) {
		const int64_t t = flat[i];
		if (t != 5 && t != 7 && t != 8 && t != 9) {
			return false;
		}
	}
	return true;
}

int BeltLinesNative::schedule_now(const int64_t *flat, int64_t n, bool batch) {
	int dropped = 0;
	std::vector<Event> puts; // (batch) the puts, added together after one rewind
	auto flush_puts = [&]() {
		if (puts.empty()) {
			return;
		}
		if (Engine::scoped_events) {
			// (round 14, --belt-v2-scoped-events) one scoped rewind and replay per line group the puts fall in
			dropped += eng.add_events_grouped(puts);
			puts.clear();
			return;
		}
		// one rewind to the oldest put the window holds, every put queued, one step back (not a replay each)
		const int64_t target = eng.tick();
		int64_t lo = INT64_MAX;
		for (const Event &e : puts) {
			if (e.tick <= target && target - e.tick + 1 <= eng.held()) {
				lo = std::min(lo, e.tick);
			}
		}
		const bool rw = lo != INT64_MAX && eng.rewind(int32_t(target - lo + 1));
		for (const Event &e : puts) {
			if (e.tick <= target && (!rw || e.tick < lo)) {
				if (!eng.add_event(e)) {
					dropped++; // (older than the window)
				}
				continue;
			}
			eng.add_event(e); // (ahead of the rewound engine: queued)
		}
		if (rw) {
			eng.step_to(target);
		}
		puts.clear();
	};
	for (int64_t i = 0; i + 8 <= n; i += 8) {
		Event e;
		const int64_t type = flat[i];
		e.tick = flat[i + 1];
		e.piece = flat[i + 2];
		if (type == 8) {
			// (edge flow, route_ef) [8, tick, piece, mode, amount, own, 0, 0]: a lane leading out let go or held by the
			// bridge's `ef` run (EV_SINK; mode 2 a distance; mode 3 no event, the ownership only); own > 0 the wire leaves
			// its holds to these till then, -1 none
			e.kind = EV_SINK;
			e.mode = uint8_t(flat[i + 3]);
			e.amount = int32_t(flat[i + 4]);
			const int64_t own = flat[i + 5];
			if (own > 0) {
				int64_t &u = wst.edge_owned[e.piece];
				u = std::max(u, own);
				if (e.mode == 1) {
					wst.sink_confirmed_free.insert(e.piece);
				}
			} else if (own < 0) {
				wst.edge_owned.erase(e.piece);
				wst.sink_confirmed_free.erase(e.piece);
				wst.edge_backs++;
				if (ef_handback_seed_.load(std::memory_order_acquire) && flat[i + 3] == 3 && e.amount > 0) {
					WireStats::FrontSeen &fs = wst.front_seen[e.piece];
					if (fs.tick < e.tick) {
						fs.uid = 0;
						fs.pos = -1;
						fs.tick = e.tick;
					}
					fs.quiet_at = -1;
				}
			}
			if (flat[i + 3] == 3) {
				continue;
			}
			if (e.mode == 2 && e.amount > 0) {
				wst.edge_runs++;
			} else if (e.mode == 1) {
				wst.edge_open++;
			}
			// (older than the window: at its oldest tick, or now with no window held; the run itself is lost, its
			// hold kept)
			const int64_t lo = eng.tick() - int64_t(eng.held()) + 1;
			if (e.tick <= eng.tick() && e.tick < lo) {
				wst.edge_late++;
				if (lo > eng.tick()) {
					e.tick = eng.tick();
					eng.apply_now(e);
					continue;
				}
				e.tick = lo;
			}
			if (batch) {
				puts.push_back(e);
			} else if (!eng.add_event(e)) {
				e.tick = eng.tick();
				eng.apply_now(e);
			}
			continue;
		}
		if (type == 9) {
			// (M5) EV_STOP: [9, tick, piece, stopped_01, 0, 0, 0, 0]
			e.kind = EV_STOP;
			e.amount = int32_t(flat[i + 3]);
			wst.stand_stops.insert(e.piece);
			if (batch) {
				puts.push_back(e);
			} else if (!eng.add_event(e)) {
				e.tick = eng.tick();
				eng.apply_now(e);
			}
			continue;
		}
		e.pos = int32_t(flat[i + 3]);
		e.uid = uint64_t(flat[i + 4]);
		e.item_kind = int32_t(flat[i + 5]);
		e.stack = int32_t(flat[i + 6]);
		if (type == 3) {
			if (Engine::sched_order) {
				flush_puts();
			}
			e.kind = EV_NAMED;
			e.uids = {uint64_t(flat[i + 4]), uint64_t(flat[i + 7])};
			const int32_t li = Engine::sched_order && Engine::scoped_events && e.piece >= 0 ? eng.line_of_piece(e.piece) : -1;
			const bool ok = li >= 0 ? eng.add_event_in(e, li) : eng.add_event(e);
			if (!ok) {
				// (older than the window: renamed where it is, as before)
				Event r;
				r.tick = eng.tick();
				r.kind = EV_RENAME;
				r.piece = e.piece;
				r.uids = e.uids;
				eng.apply_now(r);
				drill_fix_late++;
			}
			continue;
		}
		if (type == 4 || type == 5) {
			// (round 12, schedule_async from route_ie) an inserter's or a Z drop's put, as put() / put_once()
			e.kind = EV_PUT;
			e.mode = type == 5 ? PUT_ONCE : e.mode;
			e.spoil_tick = flat[i + 7];
			if (batch) {
				puts.push_back(e);
			} else if (!eng.add_event(e)) {
				dropped++;
			}
			continue;
		}
		if (type == 7) {
			// (--belt-v2-predict-takes, schedule_async from route_ie) an inserter's pick, as take_hand(): [7, tick, piece,
			// within, 0, kind, count, second piece]; within: it may have been that many ticks earlier
			e.kind = EV_TAKE_RULE;
			e.mode = TAKE_HAND;
			e.amount = int32_t(flat[i + 3]); // (the ticks it may have been earlier; 0 from `hsw`)
			if (flat[i + 7] > 0) {
				e.uids = { uint64_t(flat[i + 7]) };
			}
			if (e.amount > 0 && wst.hand_pick_read(e.piece, flat[i + 7], e.tick, e.amount)) {
				continue;
			}
			if (eng.det_cfg.bp_on() && e.tick >= eng.tick()) {
				for (int64_t pk : { e.piece, flat[i + 7] }) {
					if (pk > 0) {
						const int32_t li = eng.line_of_piece(pk);
						if (li >= 0) {
							Line &L = eng.lines[size_t(li)];
							if (L.bp.ins_next_take_tick < eng.tick() || e.tick < L.bp.ins_next_take_tick) {
								L.bp.ins_next_take_tick = e.tick;
							}
							L.bp.computed_tick = -1;
						}
					}
				}
			}
			if (batch) {
				puts.push_back(e);
			} else if (!eng.add_event(e)) {
				dropped++;
			}
			continue;
		}
		if (type == 6) {
			// (schedule_async from route_pku) F's take on its tick, as take(tick, uid, piece_hint)
			e.kind = EV_TAKE;
			if (batch) {
				puts.push_back(e);
			} else if (!eng.add_event(e)) {
				dropped++;
			}
			continue;
		}
		if (type == 0) {
			e.kind = EV_PUT;
			e.mode = PUT_RULE;
		} else if (type == 1) {
			e.kind = EV_RENAME;
			e.uids = {uint64_t(flat[i + 4]), uint64_t(flat[i + 7])};
		} else {
			e.kind = EV_TAKE;
		}
		if (type != 0) {
			if (Engine::sched_order) {
				flush_puts();
				if (type == 1) {
					if (e.tick > eng.tick()) {
						eng.add_event(e);
					} else {
						e.tick = eng.tick();
						eng.apply_now(e);
					}
				} else {
					if (e.tick > eng.tick()) {
						eng.add_event(e);
					} else if (e.tick == eng.tick()) {
						eng.apply_now(e);
					} else {
						const int32_t li = Engine::scoped_events && e.piece >= 0 ? eng.line_of_piece(e.piece) : -1;
						if (!(li >= 0 ? eng.add_event_in(e, li) : eng.add_event(e))) {
							e.tick = eng.tick();
							eng.apply_now(e);
						}
					}
				}
			} else {
				e.tick = eng.tick();
				eng.apply_now(e);
			}
		} else if (batch) {
			puts.push_back(e);
		} else if (!eng.add_event(e)) {
			dropped++;
		}
	}
	flush_puts();
	return dropped;
}

// (tests) The line place of `uid` on line `line` at the end of tick `tick` (held), -1 when not there.
int64_t BeltLinesNative::place_at(int64_t line, int64_t uid, int64_t tick) {
	sync();
	std::vector<Item> its;
	std::vector<int32_t> pl;
	std::vector<Block> bl;
	if (!eng.line_at(int32_t(line), tick, its, pl, bl)) {
		return -2;
	}
	for (size_t q = 0; q < its.size(); ++q) {
		if (int64_t(its[q].uid) == uid) {
			return pl[q];
		}
	}
	return -1;
}

int BeltLinesNative::sink(int64_t tick, int64_t piece, int mode, int amount, int64_t own) {
	sync();
	const int64_t rec[8] = { 8, tick, piece, mode, amount, own, 0, 0 };
	const int dropped = schedule_now(rec, 8);
	done_tick_.store(eng.tick(), std::memory_order_release);
	return dropped;
}

PackedInt64Array BeltLinesNative::sink_state(int64_t piece) {
	sync();
	PackedInt64Array out;
	const int32_t li = eng.line_of_piece(piece);
	if (li < 0) {
		return out;
	}
	const Line &L = eng.lines[size_t(li)];
	out.push_back(L.sink_free ? 1 : 0);
	out.push_back(L.sink_budget);
	auto it = wst.edge_owned.find(piece);
	out.push_back(it == wst.edge_owned.end() ? -1 : it->second);
	return out;
}

bool BeltLinesNative::take(int64_t tick, int64_t uid, int64_t piece_hint) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_TAKE;
	e.uid = uint64_t(uid);
	e.piece = piece_hint;
	return eng.add_event(e);
}

bool BeltLinesNative::take_rule(int64_t tick, int64_t piece) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_TAKE_RULE;
	e.piece = piece;
	return eng.add_event(e);
}

// (--belt-v2-predict-takes) An inserter's pick (`ie` kind 1) on its tick: `count` items of `kind` (0 any), the hindmost
// on lane `piece` as it stood the tick before, else on `piece2` (-1 none). Part of the step (EV_TAKE_RULE, TAKE_HAND).
// `within`: the pick may have been that many ticks earlier; false when a read of its lane in between has it already.
bool BeltLinesNative::take_hand(int64_t tick, int64_t piece, int64_t piece2, int kind, int count, int within) {
	sync();
	if (within > 0 && wst.hand_pick_read(piece, piece2, tick, within)) {
		return false;
	}
	Event e;
	e.tick = tick;
	e.kind = EV_TAKE_RULE;
	e.mode = TAKE_HAND;
	e.piece = piece;
	e.item_kind = kind;
	e.stack = std::max(1, count);
	e.amount = within;
	if (piece2 > 0) {
		e.uids = { uint64_t(piece2) };
	}
	return eng.add_event(e);
}

bool BeltLinesNative::front_gone(int64_t tick, int64_t piece, const PackedInt64Array &uids) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_FRONT;
	e.mode = FRONT_GONE;
	e.piece = piece;
	for (int64_t i = 0; i < uids.size(); ++i) {
		e.uids.push_back(uint64_t(uids[i]));
	}
	return eng.add_event(e);
}

bool BeltLinesNative::front_present(int64_t tick, int64_t piece, const PackedInt64Array &data) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_FRONT;
	e.mode = FRONT_PRESENT;
	e.piece = piece;
	for (int64_t i = 0; i + 2 < data.size(); i += 3) {
		int32_t pi = eng.piece_index(data[i + 1]);
		if (pi < 0) {
			continue;
		}
		e.uids.push_back(uint64_t(data[i]));
		e.places.push_back(eng.pieces[pi].off + int32_t(data[i + 2]));
	}
	return eng.add_event(e);
}

bool BeltLinesNative::rebuild(int64_t tick, int64_t piece, const PackedInt64Array &items) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_REBUILD;
	e.piece = piece;
	for (int64_t i = 0; i + 4 < items.size(); i += 5) {
		SnapItem s;
		s.piece = items[i];
		s.pos = int32_t(items[i + 1]);
		s.uid = uint64_t(items[i + 2]);
		s.kind = int32_t(items[i + 3]);
		s.stack = int32_t(items[i + 4]);
		s.flags = SNAP_OBSERVED;
		e.snap.push_back(s);
	}
	return eng.add_event(e);
}

void BeltLinesNative::step_to(int64_t tick) {
	sync();
	if (tick - eng.tick() >= 15) {
		Wire::scan_temp_ttl(eng, wst, true);
	}
	eng.step_to(tick);
	Wire::scan_temp_ttl(eng, wst, false);
	done_tick_.store(eng.tick(), std::memory_order_release);
}

double BeltLinesNative::step_timed(int ticks) {
	sync();
	auto t0 = std::chrono::steady_clock::now();
	eng.step_to(eng.tick() + ticks);
	auto t1 = std::chrono::steady_clock::now();
	done_tick_.store(eng.tick(), std::memory_order_release);
	return std::chrono::duration<double, std::micro>(t1 - t0).count();
}

bool BeltLinesNative::rewind(int k) {
	sync();
	const bool r = eng.rewind(k);
	done_tick_.store(eng.tick(), std::memory_order_release);
	return r;
}

PackedInt64Array BeltLinesNative::items() const {
	sync();
	PackedInt64Array out;
	std::vector<int32_t> pl;
	for (const Line &L : eng.lines) {
		eng.line_places(L, pl);
		size_t n = 0;
		for (size_t b = 0; b < L.blocks.size(); ++b) {
			for (int32_t k = 0; k < L.blocks[b].count; ++k, ++n) {
				const int32_t d = pl[n];
				const int32_t pi = eng.piece_at(L, d);
				const Item &it = L.items[L.blocks[b].start + k];
				out.push_back(int64_t(it.uid));
				out.push_back(pi < 0 ? -1 : eng.pieces[pi].key);
				out.push_back(pi < 0 ? d : d - eng.pieces[pi].off);
				out.push_back(L.id);
				out.push_back(int64_t(b));
			}
		}
	}
	return out;
}

PackedInt64Array BeltLinesNative::line_items(int line) const {
	sync();
	PackedInt64Array out;
	if (line < 0 || line >= int(eng.lines.size())) {
		return out;
	}
	const Line &L = eng.lines[line];
	std::vector<int32_t> pl;
	eng.line_places(L, pl);
	size_t n = 0;
	for (size_t b = 0; b < L.blocks.size(); ++b) {
		for (int32_t k = 0; k < L.blocks[b].count; ++k, ++n) {
			out.push_back(int64_t(L.items[L.blocks[b].start + k].uid));
			out.push_back(pl[n]);
			out.push_back(int64_t(b));
		}
	}
	return out;
}

PackedInt64Array BeltLinesNative::blocks(int line) const {
	sync();
	PackedInt64Array out;
	if (line < 0 || line >= int(eng.lines.size())) {
		return out;
	}
	for (const Block &B : eng.lines[line].blocks) {
		out.push_back(B.place);
		out.push_back(B.count);
		out.push_back(B.extent);
	}
	return out;
}

int BeltLinesNative::line_count() const {
	sync();
	int n = 0;
	for (const auto &l : eng.lines) if (!l.pieces.empty()) n++; // a patch leaves freed ids as empty slots
	return n;
}
int BeltLinesNative::line_of(int64_t piece) const { sync(); return eng.line_of_piece(piece); }

PackedInt64Array BeltLinesNative::lines_in_raw(const int64_t *keys, const float *xs, const float *ys, int64_t n,
		double sx, double sy, double r) const {
	const auto t0 = std::chrono::steady_clock::now();
	sync();
	const auto t1 = std::chrono::steady_clock::now();
	std::vector<int64_t> out;
	for (int64_t i = 0; i < n; ++i) {
		if (r >= 0.0 && (std::abs(double(xs[i]) - sx) > r || std::abs(double(ys[i]) - sy) > r)) {
			continue;
		}
		const int li = eng.line_of_piece(keys[i]);
		if (li >= 0) {
			out.push_back(li);
		}
	}
	std::sort(out.begin(), out.end());
	out.erase(std::unique(out.begin(), out.end()), out.end());
	PackedInt64Array a;
	a.resize(int64_t(out.size()));
	if (!out.empty()) {
		std::memcpy(a.ptrw(), out.data(), out.size() * sizeof(int64_t));
	}
	const auto t2 = std::chrono::steady_clock::now();
	lin_n_++;
	lin_sync_us_ += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count());
	lin_us_ += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(t2 - t1).count());
	return a;
}

PackedInt64Array BeltLinesNative::lines_in(const PackedInt64Array &keys, const PackedFloat32Array &xs,
		const PackedFloat32Array &ys, double sx, double sy, double r) const {
	const int64_t n = std::min(keys.size(), std::min(xs.size(), ys.size()));
	return lines_in_raw(keys.ptr(), xs.ptr(), ys.ptr(), n, sx, sy, r);
}

PackedInt64Array BeltLinesNative::lines_in_router(Object *router_obj, double sx, double sy, double r) const {
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	if (rt == nullptr) {
		return PackedInt64Array();
	}
	rt->sync_line_cache();
	const auto &ks = rt->lc_keys_vec();
	const auto &xs = rt->lc_x_vec();
	const auto &ys = rt->lc_y_vec();
	const int64_t n = int64_t(std::min(ks.size(), std::min(xs.size(), ys.size())));
	return lines_in_raw(ks.data(), xs.data(), ys.data(), n, sx, sy, r);
}

PackedInt64Array BeltLinesNative::line_info(int line) const {
	sync();
	PackedInt64Array out;
	if (line < 0 || line >= int(eng.lines.size())) {
		return out;
	}
	const Line &L = eng.lines[line];
	out.push_back(L.speed);
	out.push_back(L.length);
	out.push_back(L.end);
	out.push_back(L.next_line);
	out.push_back(int64_t(L.pieces.size()));
	out.push_back(L.count());
	out.push_back(L.awake ? 1 : 0);
	out.push_back(L.sink_free ? 1 : 0);
	out.push_back(L.blocks.empty() ? -1 : L.blocks[0].place); // (8: the front's place, -1 empty)
	return out;
}

PackedInt64Array BeltLinesNative::line_junction(int line) const {
	sync();
	PackedInt64Array out;
	if (line < 0 || line >= int(eng.lines.size())) {
		return out;
	}
	const Line &L = eng.lines[line];
	out.push_back(L.jn);
	out.push_back(L.jn_half);
	out.push_back(L.unsure_until);
	out.push_back(L.born);
	return out;
}

PackedInt64Array BeltLinesNative::line_pieces(int line) const {
	sync();
	PackedInt64Array out;
	if (line < 0 || line >= int(eng.lines.size())) {
		return out;
	}
	for (int32_t pi : eng.lines[line].pieces) {
		out.push_back(eng.pieces[pi].key);
	}
	return out;
}

PackedInt32Array BeltLinesNative::order() const {
	sync();
	PackedInt32Array out;
	for (int32_t li : eng.order) {
		out.push_back(li);
	}
	return out;
}

PackedInt64Array BeltLinesNative::ledger(int line) const {
	sync();
	PackedInt64Array out;
	if (line < 0 || line >= int(eng.lines.size())) {
		return out;
	}
	const Line &L = eng.lines[line];
	const Ledger &g = L.ledger;
	out.push_back(L.count());
	out.push_back(g.in_put);
	out.push_back(g.in_hand);
	out.push_back(g.in_rebuild);
	out.push_back(g.out_take);
	out.push_back(g.out_hand);
	out.push_back(g.out_front);
	out.push_back(g.out_rebuild);
	// (M2)
	out.push_back(g.in_cross);
	out.push_back(g.out_cross);
	out.push_back(g.in_join);
	out.push_back(g.out_join);
	out.push_back(g.in_back);
	out.push_back(g.out_back);
	out.push_back(g.out_spoil);
	return out;
}

bool BeltLinesNative::ledger_ok() const { sync(); return eng.ledger_ok(); }
bool BeltLinesNative::check_blocks() const { sync(); return eng.check_blocks(); }

PackedInt64Array BeltLinesNative::invariant_counts() const {
	sync();
	int64_t dup = 0, overlap = 0, order = 0, oob = 0, prov = 0, zero = 0, drift = 0;
	eng.invariant_counts(dup, overlap, order, oob, prov, zero, drift);
	PackedInt64Array out;
	out.push_back(dup);
	out.push_back(overlap);
	out.push_back(order);
	out.push_back(oob);
	out.push_back(prov);
	out.push_back(zero);
	out.push_back(drift);
	return out;
}

int64_t BeltLinesNative::state_hash() const { sync(); return int64_t(eng.state_hash()); }

Dictionary BeltLinesNative::stats() const {
	sync();
	Dictionary d;
	const Stats &s = eng.stats;
	d["ticks"] = s.ticks;
	d["lines_stepped"] = s.lines_stepped;
	d["lines_asleep"] = s.lines_asleep;
	d["blocks_visited"] = s.blocks_visited;
	d["splits"] = s.splits;
	d["joins"] = s.joins;
	d["handovers"] = s.handovers;
	d["rewinds"] = s.rewinds;
	d["rewound_ticks"] = s.rewound_ticks;
	d["fwd_us"] = s.fwd_us;
	d["scoped_us"] = s.scoped_us;
	d["rewind_us"] = s.rewind_us;
	d["ssaves_dropped"] = s.ssaves_dropped;
	d["undo_bytes"] = eng.undo_bytes();
	d["scoped_relabel_kept"] = s.scoped_relabel_kept;
	d["grp_uid_builds"] = s.grp_uid_builds;
	d["grp_uid_absent"] = s.grp_uid_absent;
	d["grp_uid_differ"] = s.grp_uid_differ;
	d["scans"] = s.scans;
	d["scans_none"] = s.scans_none;
	d["scan_us"] = s.scan_us;
	d["uid_unindexed"] = s.uid_unindexed;
	{
		PackedInt64Array sc;
		for (int i = 0; i < 8; ++i) {
			sc.push_back(s.scan_site[i]);
		}
		d["scan_site"] = sc;
	}
	{
		PackedInt64Array r;
		for (int i = 0; i < 16; ++i) {
			r.push_back(s.rl_diag[i]);
		}
		d["rl_diag"] = r;
	}
	{
		PackedInt64Array a;
		for (int i = 0; i < 10; ++i) {
			a.push_back(s.rp_us[i]);
			a.push_back(s.rw_n[i]);
			a.push_back(s.rw_ticks[i]);
		}
		d["by_cause"] = a; // (RW_*: replay us, rewinds, rewound ticks)
		PackedInt64Array b;
		for (int i = 0; i < 16; ++i) {
			b.push_back(s.broken_by[i]);
		}
		for (int i = 0; i < 4; ++i) {
			b.push_back(s.broken_rel[i]);
		}
		d["broken_by"] = b;
	}
	d["scoped_replays"] = s.scoped_replays;
	d["scoped_lines"] = s.scoped_lines;
	d["scoped_fallbacks"] = s.scoped_fallbacks;
	d["scoped_fb_ids"] = s.scoped_fb_ids;
	d["scoped_fb_event"] = s.scoped_fb_event;
	d["scoped_fb_big"] = s.scoped_fb_big;
	d["late_refused"] = s.late_refused;
	d["hand_takes"] = s.hand_takes;
	d["hand_takes_none"] = s.hand_takes_none;
	d["hand_takes_read"] = wst.hand_takes_read;
	d["hand_takes_unsure"] = s.hand_takes_unsure;
	d["hand_takes_part"] = s.hand_takes_part;
	d["crossings"] = s.crossings;
	d["side_joins"] = s.side_joins;
	d["fates"] = s.fates;
	d["holds"] = s.holds;
	d["holds_ended"] = s.holds_ended;
	d["fates_refused"] = s.fates_refused;
	d["trickle_crossed"] = s.trickle_crossed;
	d["trickle_refused"] = s.trickle_refused;
	d["fate_past_hold"] = s.fate_past_hold;
	d["fate_past_hint"] = s.fate_past_hint;
	d["holds_refused"] = s.holds_refused;
	d["sendbacks"] = s.sendbacks;
	d["relabels"] = s.relabels;
	d["relabels_refused"] = s.relabels_refused;
	d["shifts"] = s.shifts;
	d["piece_sets"] = s.piece_sets;
	d["order_cycles"] = s.order_cycles;
	d["join_contested"] = s.join_contested;
	d["extra_step_unsure"] = s.extra_step_unsure;
	int64_t untaught = 0, unsure_sides = 0;
	for (const SplitSide &S : eng.sides) {
		untaught += S.taught ? 0 : 1;
		unsure_sides += S.mode == MODE_UNSURE ? 1 : 0;
	}
	d["sides"] = int64_t(eng.sides.size());
	d["side_loads"] = int64_t(eng.joins.size());
	d["sides_untaught"] = untaught;
	d["unsure_sides"] = unsure_sides;
	d["spoils_transformed"] = s.spoils_transformed;
	d["spoils_vanished"] = s.spoils_vanished;
	d["invariant_checks"] = s.invariant_checks;
	d["invariant_violations"] = s.invariant_violations;
	d["hold_uid_mismatch_held"] = s.hold_uid_mismatch_held;
	d["patch_events_pruned"] = s.patch_events_pruned;
	int64_t blocks = 0, items = 0;
	for (const Line &L : eng.lines) {
		blocks += int64_t(L.blocks.size());
		items += L.count();
	}
	d["blocks"] = blocks;
	d["items"] = items;
	return d;
}

static std::vector<Piece> pieces_of(const int64_t *pieces, int64_t n,
		const BeltLaneRouterNative *rt = nullptr, const std::vector<uint8_t> *stop_flags = nullptr) {
	std::vector<Piece> ps;
	size_t idx = 0;
	for (int64_t i = 0; i + 5 < n; i += 6, ++idx) {
		Piece p;
		p.key = pieces[i];
		p.length = int32_t(pieces[i + 1]);
		p.speed = int32_t(pieces[i + 2]);
		p.next_key = pieces[i + 3];
		p.end = uint8_t(pieces[i + 4]);
		p.shape = uint8_t(pieces[i + 5]);
		if (stop_flags != nullptr && idx < stop_flags->size()) {
			p.stopped = (*stop_flags)[idx] != 0;
		} else if (rt != nullptr) {
			p.stopped = rt->unit_stopped((p.key - 1) / 8);
		}
		ps.push_back(p);
	}
	return ps;
}

static std::vector<Piece> pieces_of(const PackedInt64Array &pieces, const BeltLaneRouterNative *rt = nullptr) {
	return pieces_of(pieces.ptr(), pieces.size(), rt, nullptr);
}

static std::vector<SnapItem> snap_of(const int64_t *items, int64_t n, int stride = 5) {
	std::vector<SnapItem> its;
	for (int64_t i = 0; i + stride - 1 < n; i += stride) {
		SnapItem s;
		s.piece = items[i];
		s.pos = int32_t(items[i + 1]);
		s.uid = uint64_t(items[i + 2]);
		s.kind = int32_t(items[i + 3]);
		s.stack = int32_t(items[i + 4]);
		if (stride >= 6) {
			s.spoil_tick = items[i + 5];
		}
		s.flags = SNAP_OBSERVED;
		its.push_back(s);
	}
	return its;
}

static std::vector<SnapItem> snap_of(const PackedInt64Array &items, int stride = 5) {
	return snap_of(items.ptr(), items.size(), stride);
}

PackedInt64Array BeltLinesNative::observe(const PackedInt64Array &obs, int64_t until) {
	sync();
	std::vector<int64_t> out;
	Wire::observe(eng, obs.ptr(), obs.size(), until, out, wst);
	eng.check_invariants_if_enabled();
	refresh_split_diag_snap();
	done_tick_.store(eng.tick(), std::memory_order_release);
	PackedInt64Array r;
	r.resize(int64_t(out.size()));
	for (size_t i = 0; i < out.size(); ++i) {
		r.set(int64_t(i), out[i]);
	}
	return r;
}

Dictionary BeltLinesNative::wire_stats() const {
	sync();
	Dictionary d;
	d["observed"] = wst.observed;
	d["same"] = wst.by_outcome[OUT_SAME];
	d["port"] = wst.by_outcome[OUT_PORT];
	d["shift"] = wst.by_outcome[OUT_SHIFT];
	d["whole"] = wst.by_outcome[OUT_WHOLE];
	d["stale"] = wst.by_outcome[OUT_STALE];
	d["unknown"] = wst.by_outcome[OUT_UNKNOWN];
	d["differ"] = wst.by_outcome[OUT_DIFFER];
	d["events"] = wst.events;
	d["rewinds"] = wst.rewinds;
	d["sink_holds"] = wst.sink_holds;
	d["sink_stands"] = wst.sink_stands;
	d["quiet_redos"] = wst.quiet_redos;
	d["puts_backdated"] = wst.puts_backdated;
	d["puts_backdate_tried"] = wst.puts_backdate_tried;
	d["new_backdated"] = wst.new_backdated;
	d["new_backdate_tried"] = wst.new_backdate_tried;
	d["new_backdate_batches"] = wst.new_backdate_batches;
	d["shift_kept"] = wst.shift_kept;
	d["shift_runs_cut"] = wst.shift_runs_cut;
	d["shift_front_kept"] = wst.shift_front_kept;
	d["shift_front_filled"] = wst.shift_front_filled;
	d["row_fates"] = wst.row_fates;
	d["row_hint_fronts"] = wst.row_hint_fronts;
	d["row_taught"] = wst.row_taught;
	d["wall_renames"] = wst.wall_renames;
	d["read_slips"] = wst.read_slips;
	d["names_left"] = wst.names_left;
	d["shift_rooms"] = wst.shift_rooms;
	d["shift_room_items"] = wst.shift_room_items;
	d["stand_fills"] = wst.stand_fills;
	d["stand_fill_items"] = wst.stand_fill_items;
	d["shifts_far"] = wst.shifts_far;
	d["shifts_ring_far"] = wst.shifts_ring_far;
	d["shifts_touch"] = wst.shifts_touch;
	d["ring_shifts_cut"] = wst.ring_shifts_cut;
	d["sink_kept"] = wst.sink_kept;
	d["sink_start_held"] = wst.sink_start_held;
	d["sink_start_frees"] = wst.sink_start_frees;
	d["sink_guess_frees"] = wst.sink_guess_frees;
	d["line_relabels"] = wst.line_relabels;
	d["line_relabel_items"] = wst.line_relabel_items;
	d["pf_checks"] = wst.pf_checks;
	d["pf_differ"] = wst.pf_differ;
	d["sink_frees"] = wst.sink_frees;
	d["sink_mid_frees"] = wst.sink_mid_frees;
	d["edge_runs"] = wst.edge_runs;
	d["edge_open"] = wst.edge_open;
	d["creep_lets"] = wst.creep_lets;
	d["creep_stays"] = wst.creep_stays;
	d["creep_runs"] = wst.creep_runs;
	d["edge_backs"] = wst.edge_backs;
	d["edge_late"] = wst.edge_late;
	d["edge_skips"] = wst.edge_skips;
	d["edge_owned"] = int64_t(wst.edge_owned.size());
	d["renamed"] = wst.renamed;
	d["rekinded"] = wst.rekinded;
	d["temp_back"] = wst.temp_back;
	d["hold_kept_reads"] = wst.hold_kept_reads;
	d["gone_more"] = wst.gone_more;
	d["kept_seen"] = wst.kept_seen;
	d["kept_back"] = wst.kept_back;
	d["kept_drawn"] = wst.kept_drawn;
	d["kept_late"] = wst.kept_late;
	d["kept_waits"] = wst.kept_waits;
	d["kept_not_gone"] = wst.kept_not_gone;
	d["kept_far"] = wst.kept_far;
	d["dated"] = wst.dated;
	d["gone_backdated"] = wst.gone_backdated;
	d["rekind_shifts"] = wst.rekind_shifts;
	d["rekind_shift_items"] = wst.rekind_shift_items;
	d["rekind_ahead_n"] = wst.rekind_ahead_n;
	d["rekind_best"] = wst.rekind_best;
	d["rekind_best_weak"] = wst.rekind_best_weak;
	d["rekind_best_none"] = wst.rekind_best_none;
	d["hold_kept_rows"] = wst.hold_kept_rows;
	d["hold_end_timer"] = wst.hold_end_timer;
	d["hold_end_moved"] = wst.hold_end_moved;
	d["hold_end_other"] = wst.hold_end_other;
	d["hold_end_row"] = wst.hold_end_row;
	{
		String rs;
		for (int q = 0; q < 16; ++q) {
			rs += String::num_int64(wst.row_span[q]) + (q < 15 ? "," : "");
		}
		d["row_span"] = rs;
	}
	d["rekind_reads"] = wst.rekind_reads;
	d["drill_fix_same"] = eng.stats.named_same;
	d["drill_fix_moved"] = eng.stats.named_moved;
	d["drill_fix_late"] = drill_fix_late;
	d["relabel"] = wst.by_outcome[OUT_RELABEL];
	d["fate_obs"] = wst.by_outcome[OUT_FATE];
	d["hold_obs"] = wst.by_outcome[OUT_HOLD];
	d["back_obs"] = wst.by_outcome[OUT_BACK];
	d["fates"] = wst.fates;
	d["fates_refused"] = wst.fates_refused;
	d["holds"] = wst.holds;
	d["holds_refused"] = wst.holds_refused;
	d["engine_holds_refused"] = eng.stats.holds_refused;
	d["hold_ends"] = wst.hold_ends;
	d["holds_end_fallback"] = wst.holds_end_fallback;
	d["sendbacks"] = wst.sendbacks;
	d["sendbacks_refused"] = wst.sendbacks_refused;
	d["relabels"] = wst.relabels;
	d["teleports"] = wst.teleports;
	d["ev_hint"] = wst.ev_hint;
	d["ev_row"] = wst.ev_row;
	d["ev_held"] = wst.ev_held;
	d["ev_gone_in"] = wst.ev_gone_in;
	d["ev_absent_out"] = wst.ev_absent_out;
	d["seen_out_ok"] = wst.seen_out_ok;
	d["seen_out_fixed"] = wst.seen_out_fixed;
	d["front_ok"] = wst.front_ok;
	d["front_ahead"] = wst.front_ahead;
	d["front_back"] = wst.front_back;
	d["replayed_sh"] = wst.replayed_sh;
	d["stale_sh"] = wst.stale_sh;
	d["packed_slot_corrections"] = wst.packed_slot_corrections;
	d["open_holds"] = int64_t(wst.open_holds.size());
	d["row_flow_finite"] = wst.row_flow_finite;
	d["hold_cancel_finite"] = wst.hold_cancel_finite;
	d["shift_packed"] = wst.shift_packed;
	d["shift_packed_relabel"] = wst.shift_packed_relabel;
	d["shift_packed_cap"] = wst.shift_packed_cap;
	d["whole_preserved"] = wst.whole_preserved;
	d["no_stack_drops"] = wst.no_stack_drops;
	d["packed_quiet_skips"] = wst.packed_quiet_skips;
	d["shift_quiet_skips"] = wst.shift_quiet_skips;
	d["wall_quiet_skips"] = wst.wall_quiet_skips;
	d["shift_overlap_drops"] = wst.shift_overlap_drops;
	d["hold_uid_mismatch_held"] = eng.stats.hold_uid_mismatch_held;
	d["patch_events_pruned"] = eng.stats.patch_events_pruned;
	d["asks_suppressed"] = wst.asks_suppressed;
	d["temp_asks"] = wst.temp_asks;
	d["temp_tracked"] = int64_t(wst.temp_seen.size());
	d["sides"] = int64_t(wst.junc.size());
	d["engine_junctions"] = JunctionCalls::live();
	d["evidence_us"] = wst.evidence_us;
	d["us_total"] = wst.us_total;
	d["us_rewind"] = wst.us_rewind;
	d["us_steps"] = wst.us_steps;
	d["us_tail"] = wst.us_tail;
	return d;
}

PackedInt64Array BeltLinesNative::snapshot() const {
	sync();
	std::vector<SnapItem> v;
	Wire::snapshot(eng, v, wst.hidden_gap);
	PackedInt64Array r;
	r.resize(int64_t(v.size()) * 5);
	int64_t k = 0;
	for (const SnapItem &s : v) {
		r.set(k++, s.piece);
		r.set(k++, s.pos);
		r.set(k++, int64_t(s.uid));
		r.set(k++, s.kind);
		r.set(k++, s.stack);
	}
	return r;
}

int BeltLinesNative::rebuild_keep(const PackedInt64Array &pieces, const PackedInt64Array &fresh,
		const PackedInt64Array &fresh_pieces, int64_t tick) {
	sync();
	std::vector<int64_t> fp;
	for (int64_t i = 0; i < fresh_pieces.size(); ++i) {
		fp.push_back(fresh_pieces[i]);
	}
	Wire::rebuild_keep(eng, pieces_of(pieces), snap_of(fresh), fp, tick, &wst);
	done_tick_.store(eng.tick(), std::memory_order_release);
	return int(eng.lines.size());
}

int BeltLinesNative::patch(const PackedInt64Array &pieces, const PackedInt64Array &removed, const PackedInt64Array &fresh,
		const PackedInt64Array &fresh_pieces, int64_t tick) {
	sync();
	if (cap_id_ != 0) {
		// the drawing's tables up to the engine's tick: the patch empties the rewind window, and what the drawing has not
		// taken by then can no longer be read from it
		BeltLinesDrawNative *d = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
		if (d) {
			d->capture_from(this);
		}
	}
	std::vector<int64_t> fp;
	for (int64_t i = 0; i < fresh_pieces.size(); ++i) {
		fp.push_back(fresh_pieces[i]);
	}
	std::vector<int64_t> rm;
	for (int64_t i = 0; i < removed.size(); ++i) {
		rm.push_back(removed[i]);
	}
	const int r = Wire::patch_keep(eng, pieces_of(pieces), rm, snap_of(fresh), fp, tick, &wst);
	done_tick_.store(eng.tick(), std::memory_order_release);
	if (cap_id_ != 0) {
		BeltLinesDrawNative *d = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
		if (d) {
			d->sync_geo();
		}
	}
	return r;
}

// (round 13, --belt-v2-sync-async) An update that changes v2's lanes, as belt_v2_adapter.gd's sync path did it on the
// main thread, on the worker: observe(obs, until); the junction records (when sent); the fresh reads' rewind and split
// (_prep_fresh: reads at or before the patch's tick are its items, newer ones observed after); the pieces new to the
// engine with no read (line_of < 0 before the patch); patch; the later reads observed (or a step to `until`). The
// drawing's tables are held from its capture before the patch to its capture after, so no frame reads the lines mid-patch.
void BeltLinesNative::patch_async(const PackedInt64Array &obs, int64_t until, const PackedInt64Array &chg,
		const PackedInt64Array &removed, const PackedInt64Array &fresh, const PackedInt64Array &more,
		const PackedInt64Array &cand, const PackedInt64Array &junctions, bool has_junctions, bool snap_tick) {
	Job j;
	j.until = until;
	j.sync = true;
	auto cp = [](const PackedInt64Array &a, std::vector<int64_t> &out) {
		out.resize(size_t(a.size()));
		if (a.size() > 0) {
			std::memcpy(out.data(), a.ptr(), size_t(a.size()) * sizeof(int64_t));
		}
	};
	cp(obs, j.s_obs);
	cp(chg, j.s_chg);
	cp(removed, j.s_rm);
	cp(fresh, j.s_fresh);
	cp(more, j.s_more);
	cp(cand, j.s_cand);
	cp(junctions, j.s_junc);
	j.s_has_junc = has_junctions;
	j.s_snap = snap_tick;
	if (cap_id_ != 0) {
		j.cap = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
	}
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (!worker_.joinable()) {
			worker_ = std::thread([this] { worker_loop(); });
			sampler_start();
		}
		async_used_ = true;
		if (pending_ == 0) {
			done_tick_.store(eng.tick(), std::memory_order_release);
		}
		pending_++;
		last_until_ = until;
		j.sched.swap(pre_sched_);
		pre_sched_.clear();
		pre_ef_count_ = 0;
		j.spots.swap(pre_spots_);
		pre_spots_.clear();
		j.has_spots = pre_has_spots_;
		pre_has_spots_ = false;
		jobs_.push_back(std::move(j)); // (never deferred: the caller holds every update till it is done)
		sync_status_locked();
	}
	q_cv_.notify_all();
}

void BeltLinesNative::job_sync(const Job &j, std::vector<int64_t> &out) {
	out.clear();
	std::vector<int64_t> r;
	if (eng.lines.size() > 0 || !j.s_obs.empty()) {
		Wire::observe(eng, j.s_obs.data(), int64_t(j.s_obs.size()), j.until, r, wst);
	} else if (eng.tick() < j.until) {
		eng.step_to(j.until);
	}
	if (j.s_has_junc) {
		set_junctions_now(j.s_junc.data(), int64_t(j.s_junc.size()));
	}
	if (j.cap) {
		j.cap->capture_held(this); // (as patch(): the tables up to the engine's tick before rewind / window empty)
	}
	// _prep_fresh
	const int64_t until = j.until;
	int64_t tick = std::max<int64_t>(eng.tick(), until);
	const int stride = j.s_fresh_stride;
	const std::vector<int64_t> &F = j.s_fresh;
	if (j.s_snap && (!eng.lines.empty() || !F.empty())) {
		const int64_t et = eng.tick();
		int64_t oldest = until;
		for (size_t i = 0; i + 2 < F.size(); i += 3 + size_t(stride) * size_t(std::max<int64_t>(0, F[i + 2]))) {
			oldest = std::min(oldest, F[i + 1]);
		}
		if (eng.lines.size() > 0 && oldest < et) {
			oldest = std::max<int64_t>(oldest, et - eng.held());
			if (oldest < et) {
				eng.rewind(int32_t(et - oldest));
			}
		}
		tick = eng.lines.size() > 0 ? std::max<int64_t>(oldest, eng.tick()) : oldest;
	}
	std::vector<int64_t> items, keys, later;
	std::unordered_set<int64_t> def_keys;
	auto later_read = [&later, stride](const int64_t *its, int64_t key, int64_t t, int64_t n) {
		if (stride >= 6) {
			std::vector<int64_t> sps;
			for (int64_t q = 0; q < n; ++q) {
				const int64_t *x = its + q * stride;
				if (x[5] > 0) {
					sps.push_back(x[2]);
					sps.push_back(x[5]);
				}
			}
			if (!sps.empty()) {
				later.push_back(OBS_SPOIL);
				later.push_back(int64_t(sps.size() / 2));
				later.push_back(0);
				later.insert(later.end(), sps.begin(), sps.end());
			}
		}
		later.push_back(0); // OBS_READ
		later.push_back(key);
		later.push_back(t);
		later.push_back(n);
		for (int64_t q = 0; q < n; ++q) {
			const int64_t *x = its + q * stride; // [key, pos, uid, kind, stack(, spoil_tick)] -> [uid, kind, pos, stack]
			later.push_back(x[2]);
			later.push_back(x[3]);
			later.push_back(x[1]);
			later.push_back(x[4]);
		}
	};
	for (size_t i = 0; i + 2 < F.size(); i += 3 + size_t(stride) * size_t(F[i + 2])) {
		const int64_t key = F[i], t = F[i + 1], n = F[i + 2];
		keys.push_back(key);
		const int64_t *its = F.data() + i + 3;
		if (!j.s_snap || t <= tick) {
			items.insert(items.end(), its, its + n * stride);
		} else {
			def_keys.insert(key);
			later_read(its, key, t, n);
		}
		// (--belt-v2-fresh-reads=all) this piece's newer reads, in order
		const std::vector<int64_t> &M = j.s_more;
		for (size_t q = 0; q + 2 < M.size(); q += 3 + size_t(stride) * size_t(M[q + 2])) {
			if (M[q] == key) {
				later_read(M.data() + q + 3, key, M[q + 1], M[q + 2]);
			}
		}
	}
	std::vector<int64_t> unread;
	for (int64_t key : j.s_cand) {
		if (eng.line_of_piece(key) < 0) {
			unread.push_back(key);
		}
	}
	const std::vector<Piece> ps = pieces_of(j.s_chg.data(), int64_t(j.s_chg.size()), nullptr, &j.s_chg_stop);
	const int res = Wire::patch_keep(eng, ps, j.s_rm, snap_of(items.data(), int64_t(items.size()), stride), keys, tick, &wst,
			&def_keys);
	if (j.cap) {
		j.cap->refresh_geo_held();
	}
	if (!later.empty()) {
		std::vector<int64_t> r2;
		Wire::observe(eng, later.data(), int64_t(later.size()), until, r2, wst);
	} else if (eng.tick() < until) {
		eng.step_to(until);
	}
	out.swap(r);
	std::vector<int64_t> sr;
	sr.reserve(3 + unread.size());
	sr.push_back(res);
	sr.push_back(int64_t(eng.lines.size()));
	sr.push_back(int64_t(unread.size()));
	sr.insert(sr.end(), unread.begin(), unread.end());
	refresh_split_diag_snap();
	std::lock_guard<std::mutex> lk(q_mx_);
	sync_res_q_.push_back(std::move(sr));
	sync_jobs_++;
}

PackedInt64Array BeltLinesNative::take_sync_results() {
	std::deque<std::vector<int64_t>> q;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (sync_res_q_.empty()) {
			return PackedInt64Array();
		}
		q.swap(sync_res_q_);
	}
	size_t total = 0;
	for (const auto &v : q) {
		total += v.size();
	}
	PackedInt64Array r;
	r.resize(int64_t(total));
	int64_t *dst = r.ptrw();
	for (const auto &v : q) {
		if (!v.empty()) {
			std::memcpy(dst, v.data(), v.size() * sizeof(int64_t));
			dst += v.size();
		}
	}
	return r;
}

Dictionary BeltLinesNative::patch_stats() const {
	sync();
	Dictionary d;
	d["patches"] = eng.stats.patches;
	d["made"] = eng.stats.patch_made;
	d["kept"] = eng.stats.patch_kept;
	d["freed"] = eng.stats.patch_freed;
	d["fallbacks"] = eng.stats.patch_fallbacks;
	d["steals"] = eng.stats.patch_steals;
	d["sets"] = eng.stats.patch_sets;
	d["events_pruned"] = eng.stats.patch_events_pruned;
	d["lines"] = int64_t(eng.lines.size());
	{
		Array ph;
		for (int i = 0; i < 12; ++i) ph.push_back(eng.stats.ph_us[i]);
		d["phases_us"] = ph;
	}
	d["step_us"] = eng.stats.step_us;
	d["step_ticks"] = eng.stats.step_ticks;
	return d;
}

void BeltLinesNative::set_patch(bool on) { Engine::patch_on = on; }

int64_t BeltLinesNative::canon_hash() const {
	sync();
	return int64_t(eng.canon_hash());
}

// ---- M2: junctions, fates, holds, relabels, shifts, piece sets (M2-PLAN sections 2 and 5.2)

void BeltLinesNative::set_junctions(const PackedInt64Array &flat) {
	sync();
	set_junctions_now(flat.ptr(), flat.size());
}

void BeltLinesNative::set_junctions_now(const int64_t *flat, int64_t n_flat) {
	std::vector<Junction> js;
	const int64_t n = n_flat;
	int64_t i = 0;
	while (i < n) {
		const int64_t type = flat[i];
		if (type == 1 && i + 11 <= n) {
			Junction j;
			j.type = 1;
			j.unit = flat[i + 1];
			j.side = uint8_t(flat[i + 2] & 1);
			j.in_key[0] = flat[i + 3];
			j.in_key[1] = flat[i + 4];
			j.out_key[0] = flat[i + 5];
			j.out_key[1] = flat[i + 6];
			j.in_prio = int8_t(flat[i + 7] < 0 ? -1 : (flat[i + 7] & 1));
			j.out_prio = int8_t(flat[i + 8] < 0 ? -1 : (flat[i + 8] & 1));
			j.filter = int32_t(flat[i + 9]);
			j.mode = uint8_t(flat[i + 10]);
			js.push_back(j);
			i += 11;
		} else if (type == 2 && i + 6 <= n) {
			Junction j;
			j.type = 2;
			j.side_key = flat[i + 1];
			j.main_key = flat[i + 2];
			j.n = int32_t(flat[i + 3]);
			j.limit = int32_t(flat[i + 4]);
			j.mode = uint8_t(flat[i + 5]);
			js.push_back(j);
			i += 6;
		} else {
			break; // (a record cut short or of an unknown type: the rest can't be read)
		}
	}
	eng.set_junctions(js);
	// (integration) the wire's table from the engine's sides, so a side's index is the same on both
	std::vector<int64_t> wf;
	wf.reserve(eng.sides.size() * 6);
	for (const SplitSide &S : eng.sides) {
		wf.insert(wf.end(), { S.unit, int64_t(S.side), S.in_key[0], S.in_key[1], S.out_key[0], S.out_key[1] });
	}
	Wire::set_junctions(wst, wf.data(), int64_t(wf.size()));
}

int BeltLinesNative::side_index(int64_t unit, int side) const { sync(); return eng.side_index(unit, side); }
int BeltLinesNative::join_index(int64_t side_key) const { sync(); return eng.join_index(side_key); }
int BeltLinesNative::side_count() const { sync(); return int(eng.sides.size()); }
int BeltLinesNative::join_count() const { sync(); return int(eng.joins.size()); }

PackedInt64Array BeltLinesNative::side_info(int side) const {
	sync();
	PackedInt64Array out;
	if (side < 0 || side >= int(eng.sides.size())) {
		return out;
	}
	const SplitSide &S = eng.sides[size_t(side)];
	const int64_t v[] = { S.unit, S.side, S.in_line[0], S.in_line[1], S.out_line[0], S.out_line[1], S.in_prio, S.out_prio,
		S.filter, S.mode, S.out_turn, S.last_in, S.taught ? 1 : 0, S.crossings, S.fates_applied, S.holds_applied,
		S.last_fate_tick, int64_t(S.fates.size()), int64_t(S.holds[0].size() + S.holds[1].size()) };
	for (int64_t x : v) {
		out.push_back(x);
	}
	// (19..: the holds, [half, from, until (-1 open), front] each)
	for (int h = 0; h < 2; ++h) {
		for (const Hold &hd : S.holds[h]) {
			out.push_back(h);
			out.push_back(hd.from);
			out.push_back(hd.until == INT64_MAX ? -1 : hd.until);
			out.push_back(int64_t(hd.front));
		}
	}
	return out;
}

PackedInt64Array BeltLinesNative::join_info(int join) const {
	sync();
	PackedInt64Array out;
	if (join < 0 || join >= int(eng.joins.size())) {
		return out;
	}
	const SideJoin &J = eng.joins[size_t(join)];
	const int64_t v[] = { J.side_key, J.main_key, J.side_line, J.main_line, J.n, J.limit, J.mode, J.joins, J.fates_applied,
		J.holds_applied, J.contested, int64_t(J.fates.size()), int64_t(J.holds.size()) };
	for (int64_t x : v) {
		out.push_back(x);
	}
	return out;
}

bool BeltLinesNative::add_fate(int idx, bool is_join, int64_t uid, int out, int64_t not_before, int64_t at, int64_t expire) {
	sync();
	Fate f;
	f.uid = uint64_t(uid);
	f.out = int8_t(out < 0 ? -1 : (out & 1));
	f.not_before = not_before;
	f.at = at;
	f.expire = expire;
	return eng.add_fate(idx, is_join, f);
}

// (GDScript has no INT64_MAX literal handy: until < 0 means open)
bool BeltLinesNative::add_hold(int side, int half, int64_t from, int64_t until) {
	sync();
	return eng.add_hold(side, half, from, until < 0 ? INT64_MAX : until);
}
bool BeltLinesNative::end_hold(int side, int half, int64_t until, bool all, bool cancel_finite) {
	sync();
	return eng.end_hold(side, half, until, all, cancel_finite);
}
bool BeltLinesNative::add_join_hold(int join, int64_t from, int64_t until) {
	sync();
	return eng.add_join_hold(join, from, until < 0 ? INT64_MAX : until);
}
bool BeltLinesNative::end_join_hold(int join, int64_t until) { sync(); return eng.end_join_hold(join, until); }
void BeltLinesNative::set_side_config(int side, int in_prio, int out_prio, int filter, int mode) {
	sync();
	eng.set_side_config(side, in_prio, out_prio, filter, mode);
}
void BeltLinesNative::set_side_bits(int side, int out_turn, int last_in, bool taught) {
	sync();
	eng.set_side_bits(side, out_turn, last_in, taught);
}
void BeltLinesNative::note_front_read(int side, int half, int64_t front) {
	sync();
	eng.note_front_read(side, half, uint64_t(front));
}
int64_t BeltLinesNative::side_packed_front(int side, int half) const {
	sync();
	if (side < 0 || size_t(side) >= eng.sides.size() || half < 0 || half > 1) {
		return 0;
	}
	return int64_t(eng.sides[size_t(side)].packed_front[half]);
}
bool BeltLinesNative::relabel(int64_t from, int64_t to) { sync(); return eng.relabel(uint64_t(from), uint64_t(to)); }
int BeltLinesNative::find_uid(int64_t uid) const { sync(); return eng.find_uid(uint64_t(uid)); }
void BeltLinesNative::set_outprio_simple(bool on) { Engine::outprio_simple = on; }

static std::vector<std::string> quality_names_; // the welcome's `sfq` (main thread only; no godot String kept static)

void BeltLinesNative::set_quality_names(const PackedStringArray &names) {
	quality_names_.clear();
	Engine::normal_quality = 0;
	for (int64_t i = 0; i < names.size(); ++i) {
		quality_names_.push_back(std::string(String(names[i]).utf8().get_data()));
		if (names[i] == "normal") {
			Engine::normal_quality = uint8_t(i);
		}
	}
}

bool BeltLinesNative::shift(int64_t tick, int64_t piece, int pos, int amount) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_SHIFT;
	e.piece = piece;
	e.pos = pos;
	e.amount = amount;
	return eng.add_event(e);
}

bool BeltLinesNative::piece_set(int64_t tick, int64_t piece, const PackedInt64Array &items) {
	sync();
	Event e;
	e.tick = tick;
	e.kind = EV_PIECE_SET;
	e.piece = piece;
	for (int64_t i = 0; i + 3 < items.size(); i += 4) {
		SnapItem s;
		s.piece = piece;
		s.uid = uint64_t(items[i]);
		s.kind = int32_t(items[i + 1]);
		s.stack = int32_t(items[i + 2]);
		s.pos = int32_t(items[i + 3]);
		s.flags = SNAP_OBSERVED;
		e.snap.push_back(s);
	}
	return eng.add_event(e);
}

PackedInt64Array BeltLinesNative::piece_items(int64_t piece) const {
	sync();
	std::vector<int64_t> v;
	Wire::piece_items(eng, piece, v);
	PackedInt64Array r;
	r.resize(int64_t(v.size()));
	for (size_t i = 0; i < v.size(); ++i) {
		r.set(int64_t(i), v[i]);
	}
	return r;
}

int BeltLinesNative::held() const { sync(); return eng.held(); }

void BeltLinesNative::set_compare_only(bool on) { sync(); wst.compare_only = on; }
void BeltLinesNative::set_ring_seam(bool on) { Engine::ring_seam = on; }
void BeltLinesNative::set_tier_join(bool on) { Engine::tier_join = on; }
void BeltLinesNative::set_fill_loaders(bool on) { Engine::fill_loaders = on; }
void BeltLinesNative::set_skip_empty(bool on) { Engine::skip_empty = on; }
void BeltLinesNative::set_scoped_relabel(bool on) { Engine::scoped_relabel = on; }
void BeltLinesNative::set_group_uids(int mode) { Engine::group_uids = mode < 0 ? 0 : (mode > 2 ? 2 : mode); }
void BeltLinesNative::set_scoped_junctions(bool on) { Engine::scoped_junctions = on; }
void BeltLinesNative::set_scoped_events(bool on) { Engine::scoped_events = on; }
void BeltLinesNative::set_sched_order(bool on) { Engine::sched_order = on; }
void BeltLinesNative::set_take_after_walk(bool on) { Engine::take_after_walk = on; }
void BeltLinesNative::set_scoped_order(bool on) { Engine::scoped_order = on; }
void BeltLinesNative::set_uid_absent(int mode) { Engine::uid_absent_mode = mode; }
void BeltLinesNative::set_check_invariants(int mode) { Engine::check_invariants_mode = mode < 0 ? 0 : (mode > 2 ? 2 : mode); }
int BeltLinesNative::get_check_invariants() { return Engine::check_invariants_mode; }
void BeltLinesNative::set_strict_owner(bool on) { Engine::strict_owner = on; }
bool BeltLinesNative::get_strict_owner() { return Engine::strict_owner; }
void BeltLinesNative::set_patch_prune(bool on) { Engine::patch_prune = on; }
bool BeltLinesNative::get_patch_prune() { return Engine::patch_prune; }
void BeltLinesNative::set_hold_mismatch(bool on) { Engine::hold_mismatch = on; }
bool BeltLinesNative::get_hold_mismatch() { return Engine::hold_mismatch; }
void BeltLinesNative::set_return_preflight(bool on) { Engine::return_preflight = on; }
bool BeltLinesNative::get_return_preflight() { return Engine::return_preflight; }
void BeltLinesNative::set_drain_loaders(bool on) { Engine::drain_loaders = on; }
void BeltLinesNative::set_sink_wall_hold(bool on) { Engine::sink_wall_hold = on; }
bool BeltLinesNative::get_sink_wall_hold() { return Engine::sink_wall_hold; }
void BeltLinesNative::set_sink_ext_hold(bool on) { Engine::sink_ext_hold = on; }
bool BeltLinesNative::get_sink_ext_hold() { return Engine::sink_ext_hold; }
void BeltLinesNative::set_drain_tier(bool on) { Engine::drain_tier = on; }
void BeltLinesNative::set_join_speed(bool on) { Engine::join_speed = on; }
void BeltLinesNative::set_tier_join_free(bool on) { Engine::tier_join_free = on; }
void BeltLinesNative::set_side_back(bool on) { Engine::side_back = on; }
void BeltLinesNative::set_side_step(bool on) { Engine::side_step = on; }
void BeltLinesNative::set_hold_front(bool on) { Engine::hold_front_only = on; }
void BeltLinesNative::set_hold_end_all(bool on) { Engine::hold_end_all = on; }
void BeltLinesNative::set_hold_since(bool on) { Engine::hold_since = on; }
void BeltLinesNative::set_hold_keep_pos(int pos) { Engine::hold_keep_pos = pos; }
void BeltLinesNative::set_hold_keep_any(bool on) { Engine::hold_keep_any = on; }
void BeltLinesNative::set_gone_all(bool on) { Engine::gone_all = on; }
void BeltLinesNative::set_gone_backdate(bool on) { Engine::gone_backdate = on; }
void BeltLinesNative::set_hold_trickle(bool on) { Engine::hold_trickle = on; }
void BeltLinesNative::set_in_prio_game(bool on) { Engine::in_prio_game = on; }
void BeltLinesNative::set_fate_past_hold(bool on) { Engine::fate_past_hold = on; }
void BeltLinesNative::set_fate_past_gone_only(bool on) { Engine::fate_past_gone_only = on; }
void BeltLinesNative::set_fate_past_one(bool on) { Engine::fate_past_one = on; }
void BeltLinesNative::set_must_room(bool on) { Engine::must_room = on; }
void BeltLinesNative::set_hold_keep_ticks(int n) { Engine::hold_keep_ticks = n; }
void BeltLinesNative::set_sink_quiet(int ticks) { sync(); wst.sink_quiet = ticks < 1 ? 1 : ticks; }
void BeltLinesNative::set_shift_tail(bool on) { sync(); wst.shift_tail = on; }
void BeltLinesNative::set_sink_stand(bool on) { sync(); wst.sink_stand = on; }
void BeltLinesNative::set_sink_first(bool on) { sync(); wst.sink_first = on; }
void BeltLinesNative::set_sink_first_held(bool on) { sync(); wst.sink_first_held = on; }
void BeltLinesNative::set_stand_hold(bool on) { sync(); wst.stand_hold = on; }
void BeltLinesNative::set_stand_early(bool on) { sync(); wst.stand_early = on; }
void BeltLinesNative::set_quiet_redo(bool on) { sync(); wst.quiet_redo = on; }
void BeltLinesNative::set_quiet_after(int ticks) { sync(); wst.quiet_after = ticks < 0 ? 0 : ticks; }
void BeltLinesNative::set_shift_run(bool on) { sync(); wst.shift_run = on; }
void BeltLinesNative::set_ring_shift(int mode) { sync(); wst.ring_shift = mode; }
void BeltLinesNative::set_bus_fix(int mask) { sync(); wst.bus_fix = mask; eng.row_holds_front = (mask & BUS_ROW_HOLDS) != 0; }
void BeltLinesNative::set_sink_start_free(bool on) { sync(); wst.sink_start_free = on; }
void BeltLinesNative::set_sink_guess_backdate(bool on) { sync(); wst.sink_guess_backdate = on; wst.sink_guess.clear(); }
void BeltLinesNative::set_sink_guess_new(bool on) { sync(); wst.sink_guess_new = on; }
bool BeltLinesNative::get_sink_guess_new() const { sync(); return wst.sink_guess_new; }
void BeltLinesNative::set_sink_hold_rebuild(bool on) { sync(); wst.sink_hold_rebuild = on; }
void BeltLinesNative::set_sink_trace(const String &path) { sync(); wst.sink_trace = path.utf8().get_data(); }
void BeltLinesNative::set_packed_quiet(int n) { sync(); wst.packed_quiet = n > 0 ? n : 0; }
int BeltLinesNative::get_packed_quiet() const { sync(); return wst.packed_quiet; }
void BeltLinesNative::set_shift_quiet(int n) { sync(); wst.shift_quiet = n > 0 ? n : 0; }
int BeltLinesNative::get_shift_quiet() const { sync(); return wst.shift_quiet; }
void BeltLinesNative::set_wall_quiet(int n) { sync(); wst.wall_quiet = n > 0 ? n : 0; }
int BeltLinesNative::get_wall_quiet() const { sync(); return wst.wall_quiet; }
void BeltLinesNative::set_shift_no_overlap(bool on) { sync(); wst.shift_no_overlap = on; }
bool BeltLinesNative::get_shift_no_overlap() const { sync(); return wst.shift_no_overlap; }
void BeltLinesNative::set_whole_carry_guard(bool on) { sync(); wst.whole_carry_guard = on; }
bool BeltLinesNative::get_whole_carry_guard() const { sync(); return wst.whole_carry_guard; }
void BeltLinesNative::set_sink_shift_cap(bool on) { sync(); wst.sink_shift_cap = on; }
bool BeltLinesNative::get_sink_shift_cap() const { sync(); return wst.sink_shift_cap; }
void BeltLinesNative::set_sink_shift_rehold(bool on) { sync(); wst.sink_shift_rehold = on; }
bool BeltLinesNative::get_sink_shift_rehold() const { sync(); return wst.sink_shift_rehold; }
void BeltLinesNative::set_sink_mid_free(bool on) { sync(); wst.sink_mid_free = on; }
bool BeltLinesNative::get_sink_mid_free() const { sync(); return wst.sink_mid_free; }
void BeltLinesNative::set_row_flow_bp(bool on) { sync(); wst.row_flow_bp = on; }
bool BeltLinesNative::get_row_flow_bp() const { sync(); return wst.row_flow_bp; }
void BeltLinesNative::set_cross_piece_ask(bool on) { sync(); wst.cross_piece_ask = on; }
bool BeltLinesNative::get_cross_piece_ask() const { sync(); return wst.cross_piece_ask; }
void BeltLinesNative::set_rw_coalesce(bool on) { sync(); wst.rw_coalesce = on; }
bool BeltLinesNative::get_rw_coalesce() const { sync(); return wst.rw_coalesce; }
void BeltLinesNative::set_pc_escalate(bool on) { sync(); wst.pc_escalate = on; }
bool BeltLinesNative::get_pc_escalate() const { sync(); return wst.pc_escalate; }
void BeltLinesNative::set_temp_ttl(int ticks) {
	sync();
	const int64_t next = ticks > 0 ? int64_t(ticks) : 0;
	if (next != wst.temp_ttl) {
		wst.temp_ttl = next;
		wst.temp_scan_tick = -1;
		wst.temp_next_due = INT64_MAX;
		if (wst.temp_ttl == 0) {
			wst.temp_seen.clear();
			wst.temp_piece_asked.clear();
		}
	}
}
int BeltLinesNative::get_temp_ttl() const { sync(); return int(wst.temp_ttl); }
void BeltLinesNative::set_hidden_gap(bool on) { sync(); wst.hidden_gap = on; lines_v2::Engine::hidden_gap_ok.store(on, std::memory_order_relaxed); }
bool BeltLinesNative::get_hidden_gap() const { sync(); return wst.hidden_gap; }
void BeltLinesNative::set_hidden_gap_ok(bool on) { lines_v2::Engine::hidden_gap_ok.store(on, std::memory_order_relaxed); }
bool BeltLinesNative::get_hidden_gap_ok() { return lines_v2::Engine::hidden_gap_ok.load(std::memory_order_relaxed); }
void BeltLinesNative::set_ew_budget(bool on) { sync(); wst.ew_budget = on; }
bool BeltLinesNative::get_ew_budget() const { sync(); return wst.ew_budget; }
void BeltLinesNative::set_creep_budget(bool on) { sync(); wst.creep_budget = on; }
void BeltLinesNative::set_edge_names(bool on) { sync(); wst.edge_names = on; }
void BeltLinesNative::set_cross_kept(bool on) { sync(); wst.cross_kept = on; }
void BeltLinesNative::set_cross_date(bool on) { sync(); wst.cross_date = on; }
// (every frame: no wait for the worker)
void BeltLinesNative::set_drawn_tick(int64_t tick) { wst.drawn_tick.v.store(tick, std::memory_order_relaxed); }
bool BeltLinesNative::get_creep_budget() const { sync(); return wst.creep_budget; }
void BeltLinesNative::set_packed_no_dup(bool on) { sync(); wst.packed_no_dup = on; }
bool BeltLinesNative::get_packed_no_dup() const { sync(); return wst.packed_no_dup; }
void BeltLinesNative::set_same_line_keep(bool on) { sync(); wst.same_line_keep = on; }
bool BeltLinesNative::get_same_line_keep() const { sync(); return wst.same_line_keep; }
void BeltLinesNative::set_ring_wrap(bool on) { sync(); wst.ring_wrap = on; }
bool BeltLinesNative::get_ring_wrap() const { sync(); return wst.ring_wrap; }
PackedInt64Array BeltLinesNative::take_check_same() {
	std::deque<std::vector<int64_t>> sq;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (check_same_q_.empty()) {
			return PackedInt64Array();
		}
		sq.swap(check_same_q_);
	}
	size_t n = 0;
	for (const auto &v : sq) {
		n += v.size();
	}
	PackedInt64Array r;
	r.resize(int64_t(n));
	int64_t *dst = r.ptrw();
	for (const auto &v : sq) {
		if (!v.empty()) {
			std::memcpy(dst, v.data(), v.size() * sizeof(int64_t));
			dst += v.size();
		}
	}
	return r;
}
void BeltLinesNative::set_row_mid(int n) { sync(); wst.row_mid = n > 0 ? n : 0; }
int BeltLinesNative::get_row_mid() const { sync(); return wst.row_mid; }
void BeltLinesNative::set_row_since_max(int n) { sync(); wst.row_since_max = n > 0 ? n : 0; }
int BeltLinesNative::get_row_since_max() const { sync(); return wst.row_since_max; }
void BeltLinesNative::set_put_backdate(bool on) { sync(); wst.put_backdate = on; }
void BeltLinesNative::set_new_backdate(int ticks) { sync(); wst.new_backdate = ticks > 0 ? ticks : 0; }
void BeltLinesNative::set_new_backdate_any(bool any) { sync(); wst.new_backdate_any = any; }
void BeltLinesNative::set_new_backdate_batch(bool on) { sync(); wst.new_backdate_batch = on; }
void BeltLinesNative::set_put_spots(const PackedInt64Array &flat) {
	sync();
	put_spots_now(flat.ptr(), flat.size());
}
void BeltLinesNative::put_spots_now(const int64_t *flat, int64_t n) {
	wst.put_spots.clear();
	for (int64_t i = 0; i + 1 < n; i += 2) {
		wst.put_spots[flat[i]].push_back(int32_t(flat[i + 1]));
	}
}

void BeltLinesNative::schedule_async(const PackedInt64Array &flat, const PackedInt64Array &spots, bool has_spots) {
	std::vector<int64_t> fvec(flat.ptr(), flat.ptr() + flat.size());
	std::vector<int64_t> svec(spots.ptr(), spots.ptr() + spots.size());
	schedule_async_raw(fvec, svec, has_spots);
}

void BeltLinesNative::schedule_async_raw(const std::vector<int64_t> &flat, const std::vector<int64_t> &spots, bool has_spots, bool allow_flush) {
	const bool has_ef = sched_has_ef(flat);
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (async_used_ && (pending_ > 0 || !allow_flush)) {
			// (the worker is busy, or the caller queues observe_wire_async / wait immediately after: stage in
			// pre_sched_ so the next job runs these before its observing without spawning an extra flush job;
			// ef_pending_ only counts standalone ef flush jobs so pre_sched_ never blocks observe_wire_async)
			pre_sched_.insert(pre_sched_.end(), flat.begin(), flat.end());
			if (has_ef) {
				pre_ef_count_++;
			}
			if (has_spots) {
				pre_spots_ = spots;
				pre_has_spots_ = true;
			}
			sched_async_++;
			sync_status_locked();
			return;
		}
		if (async_used_ && flush_jobs_on_) {
			// (round 13: the worker idle) a job of their own, so the rewind and replay of the puts never run on the
			// caller's thread (the bus: a main-thread sync() applying them took 30-150 ms)
			Job j;
			j.until = eng.tick();
			j.flush = true;
			if (!pre_sched_.empty()) {
				j.sched.swap(pre_sched_);
				pre_sched_.clear();
				j.sched.insert(j.sched.end(), flat.begin(), flat.end());
			} else {
				j.sched = flat;
			}
			const int ef_add = pre_ef_count_ + (has_ef ? 1 : 0);
			pre_ef_count_ = 0;
			if (ef_add > 0) {
				ef_pending_.fetch_add(ef_add, std::memory_order_acq_rel);
				j.ef_count = ef_add;
			}
			if (has_spots) {
				j.spots = spots;
				j.has_spots = true;
				pre_spots_.clear();
				pre_has_spots_ = false;
			} else if (pre_has_spots_) {
				j.spots.swap(pre_spots_);
				pre_spots_.clear();
				j.has_spots = true;
				pre_has_spots_ = false;
			}
			if (cap_id_ != 0) {
				j.cap = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
			}
			done_tick_.store(eng.tick(), std::memory_order_release);
			pending_++;
			last_until_ = j.until;
			sched_async_++;
			flush_jobs_++;
			jobs_.push_back(std::move(j));
			sync_status_locked();
			q_cv_.notify_all();
			return;
		}
	}
	// (idle: as before, at once)
	if (has_spots) {
		put_spots_now(spots.data(), int64_t(spots.size()));
	}
	sched_dropped_ += schedule_now(flat.data(), int64_t(flat.size()), true);
	done_tick_.store(eng.tick(), std::memory_order_release);
}

int64_t BeltLinesNative::tick_queued() const {
	if (async_used_) {
		std::lock_guard<std::mutex> lk(q_mx_);
		if (pending_ > 0) {
			return std::max(last_until_, done_tick_.load());
		}
	}
	return eng.tick();
}
void BeltLinesNative::set_shift_keep(bool on) { sync(); wst.shift_keep = on; }
void BeltLinesNative::set_rewrite_log_on(bool on) {
	sync();
	wst.rw_on = on;
	if (!on) {
		wst.rw.clear();
	}
}
bool BeltLinesNative::get_rewrite_log_on() const { return wst.rw_on; } // (only the main thread sets it: no wait)
PackedInt64Array BeltLinesNative::take_rewrites() {
	if (busy()) {
		return PackedInt64Array(); // (the worker is writing them: next frame)
	}
	PackedInt64Array out;
	out.resize(int64_t(wst.rw.size()));
	for (size_t i = 0; i < wst.rw.size(); ++i) {
		out.set(int64_t(i), wst.rw[i]);
	}
	wst.rw.clear();
	return out;
}

// ---- M2, track B: splitter junctions on the wire

void BeltLinesNative::set_relabel(bool on) { sync(); wst.relabel = on; }
void BeltLinesNative::set_whole_preserve(bool on) { sync(); wst.whole_preserve = on; }
bool BeltLinesNative::get_whole_preserve() const { sync(); return wst.whole_preserve; }
void BeltLinesNative::set_sink_inherit(bool on) { sync(); wst.sink_inherit = on; }
bool BeltLinesNative::get_sink_inherit() const { sync(); return wst.sink_inherit; }
void BeltLinesNative::set_hints(bool on) { sync(); wst.hints = on; }
void BeltLinesNative::set_sink_quiet_out(int ticks) { sync(); wst.sink_quiet_out = ticks < 0 ? 0 : ticks; }
void BeltLinesNative::set_evidence_mask(int mask) { sync(); wst.evidence_mask = mask; }
void BeltLinesNative::set_absent_by_place(bool on) { sync(); wst.absent_by_place = on; }
void BeltLinesNative::set_hold_max(int ticks) { sync(); wst.hold_max_ticks = ticks < 1 ? 1 : ticks; }
void BeltLinesNative::set_asks_each_job(bool on) {
	sync();
	std::lock_guard<std::mutex> lk(q_mx_);
	asks_each_job_ = on;
}

// The worker's own requests to where the main thread can take them at any time (the end of a job, q_mx_ held). Nobody
// taking them (no bridge): the newest ASKS_WAITING_MAX are kept.
void BeltLinesNative::hand_over_asks_locked() {
	auto move_all = [](auto &from, auto &to) {
		to.insert(to.end(), from.begin(), from.end());
		from.clear();
		if (to.size() > ASKS_WAITING_MAX) {
			to.erase(to.begin(), to.end() - ptrdiff_t(ASKS_WAITING_MAX));
		}
	};
	move_all(wst.asks, asks_q_);
	move_all(wst.asks_leveled, asks_leveled_q_);
}

PackedInt64Array BeltLinesNative::take_wire_asks() {
	std::vector<int64_t> got;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		got.swap(asks_q_);
	}
	if (!busy()) { // (else the worker is writing its own list: with the job's results, or next frame)
		got.insert(got.end(), wst.asks.begin(), wst.asks.end());
		wst.asks.clear();
	}
	PackedInt64Array out;
	out.resize(int64_t(got.size()));
	for (size_t i = 0; i < got.size(); ++i) {
		out.set(int64_t(i), got[i]);
	}
	return out;
}

static Dictionary split_diag_row_to_dict(const lines_v2::SplitDiagRow &row) {
	Dictionary d;
	const int64_t first_in = lines_v2::split_mask_first_in(row.possible_states);
	const int64_t next_in = (row.in_prio >= 0) ? int64_t(row.in_prio) : (first_in >= 0 ? int64_t(1 - first_in) : int64_t(-1));
	const int64_t next_out = (row.out_prio >= 0 && row.filter == 0)
			? int64_t(row.out_prio)
			: int64_t(lines_v2::split_mask_first_out(row.possible_states));
	d["unit"] = row.unit;
	d["side"] = int64_t(row.side);
	d["mode_name"] = String(lines_v2::split_mode_name(row.pred_mode));
	d["pred_mode"] = int64_t(row.pred_mode);
	d["confidence_name"] = String(lines_v2::split_conf_name(row.confidence));
	d["confidence"] = int64_t(row.confidence);
	d["possible_states"] = int64_t(row.possible_states);
	d["states_count"] = int64_t(lines_v2::split_mask_popcount(row.possible_states));
	d["next_in"] = next_in;
	d["next_out"] = next_out;
	d["out_turn"] = int64_t(row.out_turn);
	d["last_in"] = int64_t(row.last_in);
	d["next_crossing_tick"] = row.next_crossing_tick;
	d["last_verified_tick"] = row.last_verified_tick;
	d["verify_reason_name"] = String(lines_v2::verify_reason_name(row.last_verify_reason));
	d["verify_reason"] = int64_t(row.last_verify_reason);
	d["diag_event_name"] = String(lines_v2::diag_event_name(row.last_diag_event));
	d["diag_event"] = int64_t(row.last_diag_event);
	d["diag_tick"] = row.last_diag_tick;
	d["pred_ok"] = row.pred_ok;
	d["pred_bad"] = row.pred_bad;
	d["checks_avoided"] = row.checks_avoided;
	d["out_space0"] = int64_t(row.output_space[0]);
	d["out_space1"] = int64_t(row.output_space[1]);
	d["half_blocked_mask"] = int64_t(row.half_blocked_mask);
	d["visually_equiv"] = row.visually_equiv;
	return d;
}

void BeltLinesNative::refresh_split_diag_snap() const {
	if (eng.det_cfg.split_diag) {
		std::vector<lines_v2::SplitDiagRow> snap;
		eng.build_splitter_diag_snapshot(snap);
		std::lock_guard<std::mutex> lk(q_mx_);
		split_diag_snap_.swap(snap);
	} else {
		std::lock_guard<std::mutex> lk(q_mx_);
		split_diag_snap_.clear();
	}
}

PackedInt64Array BeltLinesNative::take_wire_asks_leveled() {
	std::vector<std::pair<int64_t, uint8_t>> got;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		got.swap(asks_leveled_q_);
	}
	if (!busy()) {
		got.insert(got.end(), wst.asks_leveled.begin(), wst.asks_leveled.end());
		wst.asks_leveled.clear();
	}
	PackedInt64Array out;
	out.resize(int64_t(got.size()) * 2);
	int64_t k = 0;
	for (const auto &kv : got) {
		out.set(k++, kv.first);
		out.set(k++, int64_t(kv.second));
	}
	return out;
}

void BeltLinesNative::set_det_split(bool on) {
	sync();
	eng.det_cfg.det_split = on;
	if (!on) {
		eng.reset_det_split_state();
		wst.asks_leveled.clear();
		std::lock_guard<std::mutex> lk(q_mx_);
		asks_leveled_q_.clear();
		split_diag_snap_.clear();
	}
}

bool BeltLinesNative::get_det_split() const {
	sync();
	return eng.det_cfg.det_split;
}

void BeltLinesNative::set_split_state_recon(bool on) { sync(); eng.det_cfg.state_recon = on; }
void BeltLinesNative::set_split_backpressure(bool on) { sync(); eng.det_cfg.backpressure = on; }
void BeltLinesNative::set_split_equiv(bool on) { sync(); eng.det_cfg.equiv_routing = on; }
void BeltLinesNative::set_split_adaptive_verify(bool on) { sync(); eng.det_cfg.adaptive_verify = on; }
void BeltLinesNative::set_split_local_correct(bool on) { sync(); eng.det_cfg.local_correct = on; }
void BeltLinesNative::set_split_diag(bool on) { sync(); eng.det_cfg.split_diag = on; }
void BeltLinesNative::set_fullread_ask_suppress(bool on) { sync(); eng.det_cfg.ask_suppress = on; }

Array BeltLinesNative::splitter_diag_all() const {
	std::vector<lines_v2::SplitDiagRow> snap;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		snap = split_diag_snap_;
	}
	if (snap.empty() && !busy() && !eng.sides.empty()) {
		eng.build_splitter_diag_snapshot(snap);
	}
	Array out;
	for (const lines_v2::SplitDiagRow &row : snap) {
		out.push_back(split_diag_row_to_dict(row));
	}
	return out;
}

Array BeltLinesNative::splitter_diag_unit(int64_t unit) const {
	std::vector<lines_v2::SplitDiagRow> snap;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		snap = split_diag_snap_;
	}
	if (snap.empty() && !busy() && !eng.sides.empty()) {
		eng.build_splitter_diag_snapshot(snap);
	}
	Array out;
	for (const lines_v2::SplitDiagRow &row : snap) {
		if (row.unit == unit) {
			out.push_back(split_diag_row_to_dict(row));
		}
	}
	return out;
}

int64_t BeltLinesNative::split_diag_snap_size() const {
	std::lock_guard<std::mutex> lk(q_mx_);
	return int64_t(split_diag_snap_.size());
}
void BeltLinesNative::set_calls_log(bool on) {
	sync();
	JunctionCalls::log_on = on;
	if (!on) {
		JunctionCalls::calls_log().clear();
	}
}
PackedInt64Array BeltLinesNative::take_calls_log() {
	sync();
	std::vector<CallRec> &lg = JunctionCalls::calls_log();
	PackedInt64Array out;
	out.resize(int64_t(lg.size()) * 9);
	int64_t k = 0;
	for (const CallRec &r : lg) {
		out.set(k++, r.kind);
		out.set(k++, r.side);
		out.set(k++, r.half);
		out.set(k++, int64_t(r.uid));
		out.set(k++, int64_t(r.uid2));
		out.set(k++, r.a);
		out.set(k++, r.b);
		out.set(k++, r.out);
		out.set(k++, r.accepted ? 1 : 0);
	}
	lg.clear();
	return out;
}
bool BeltLinesNative::engine_has_junctions() const { return JunctionCalls::live(); }

void BeltLinesNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_relabel", "on"), &BeltLinesNative::set_relabel);
	ClassDB::bind_method(D_METHOD("set_whole_preserve", "on"), &BeltLinesNative::set_whole_preserve);
	ClassDB::bind_method(D_METHOD("get_whole_preserve"), &BeltLinesNative::get_whole_preserve);
	ClassDB::bind_method(D_METHOD("set_sink_inherit", "on"), &BeltLinesNative::set_sink_inherit);
	ClassDB::bind_method(D_METHOD("get_sink_inherit"), &BeltLinesNative::get_sink_inherit);
	ClassDB::bind_method(D_METHOD("set_sink_guess_new", "on"), &BeltLinesNative::set_sink_guess_new);
	ClassDB::bind_method(D_METHOD("get_sink_guess_new"), &BeltLinesNative::get_sink_guess_new);
	ClassDB::bind_method(D_METHOD("set_sink_hold_rebuild", "on"), &BeltLinesNative::set_sink_hold_rebuild);
	ClassDB::bind_method(D_METHOD("set_hints", "on"), &BeltLinesNative::set_hints);
	ClassDB::bind_method(D_METHOD("set_sink_quiet_out", "ticks"), &BeltLinesNative::set_sink_quiet_out);
	ClassDB::bind_method(D_METHOD("set_hold_max", "ticks"), &BeltLinesNative::set_hold_max);
	ClassDB::bind_method(D_METHOD("set_evidence_mask", "mask"), &BeltLinesNative::set_evidence_mask);
	ClassDB::bind_method(D_METHOD("set_absent_by_place", "on"), &BeltLinesNative::set_absent_by_place);
	ClassDB::bind_method(D_METHOD("take_wire_asks"), &BeltLinesNative::take_wire_asks);
	ClassDB::bind_method(D_METHOD("take_wire_asks_leveled"), &BeltLinesNative::take_wire_asks_leveled);
	ClassDB::bind_method(D_METHOD("set_det_split", "on"), &BeltLinesNative::set_det_split);
	ClassDB::bind_method(D_METHOD("get_det_split"), &BeltLinesNative::get_det_split);
	ClassDB::bind_method(D_METHOD("set_split_state_recon", "on"), &BeltLinesNative::set_split_state_recon);
	ClassDB::bind_method(D_METHOD("set_split_backpressure", "on"), &BeltLinesNative::set_split_backpressure);
	ClassDB::bind_method(D_METHOD("set_split_equiv", "on"), &BeltLinesNative::set_split_equiv);
	ClassDB::bind_method(D_METHOD("set_split_adaptive_verify", "on"), &BeltLinesNative::set_split_adaptive_verify);
	ClassDB::bind_method(D_METHOD("set_split_local_correct", "on"), &BeltLinesNative::set_split_local_correct);
	ClassDB::bind_method(D_METHOD("set_split_diag", "on"), &BeltLinesNative::set_split_diag);
	ClassDB::bind_method(D_METHOD("set_fullread_ask_suppress", "on"), &BeltLinesNative::set_fullread_ask_suppress);
	ClassDB::bind_method(D_METHOD("splitter_diag_all"), &BeltLinesNative::splitter_diag_all);
	ClassDB::bind_method(D_METHOD("splitter_diag_unit", "unit"), &BeltLinesNative::splitter_diag_unit);
	ClassDB::bind_method(D_METHOD("split_diag_snap_size"), &BeltLinesNative::split_diag_snap_size);
	ClassDB::bind_method(D_METHOD("set_calls_log", "on"), &BeltLinesNative::set_calls_log);
	ClassDB::bind_method(D_METHOD("take_calls_log"), &BeltLinesNative::take_calls_log);
	ClassDB::bind_method(D_METHOD("engine_has_junctions"), &BeltLinesNative::engine_has_junctions);
	ClassDB::bind_method(D_METHOD("build", "pieces", "items", "tick"), &BeltLinesNative::build);
	ClassDB::bind_method(D_METHOD("set_window", "w"), &BeltLinesNative::set_window);
	ClassDB::bind_method(D_METHOD("window"), &BeltLinesNative::window);
	ClassDB::bind_method(D_METHOD("set_sleep", "on"), &BeltLinesNative::set_sleep);
	ClassDB::bind_method(D_METHOD("set_scoped_replay", "on"), &BeltLinesNative::set_scoped_replay);
	ClassDB::bind_method(D_METHOD("tick"), &BeltLinesNative::tick);
	ClassDB::bind_method(D_METHOD("put", "tick", "piece", "pos", "uid", "kind", "stack", "spoil_tick"), &BeltLinesNative::put, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("take", "tick", "uid", "piece_hint"), &BeltLinesNative::take);
	ClassDB::bind_method(D_METHOD("set_piece_stopped", "tick", "piece", "stopped"), &BeltLinesNative::set_piece_stopped);
	ClassDB::bind_method(D_METHOD("piece_stopped", "piece"), &BeltLinesNative::piece_stopped);
	ClassDB::bind_method(D_METHOD("set_spoil_protos", "flat"), &BeltLinesNative::set_spoil_protos);
	ClassDB::bind_method(D_METHOD("schedule_stops", "tick", "router", "async_on"), &BeltLinesNative::schedule_stops);
	ClassDB::bind_method(D_METHOD("schedule", "flat"), &BeltLinesNative::schedule);
	ClassDB::bind_method(D_METHOD("sink", "tick", "piece", "mode", "amount", "own"), &BeltLinesNative::sink);
	ClassDB::bind_method(D_METHOD("sink_state", "piece"), &BeltLinesNative::sink_state);
	ClassDB::bind_method(D_METHOD("schedule_async", "flat", "spots", "has_spots"), &BeltLinesNative::schedule_async);
	ClassDB::bind_method(D_METHOD("tick_queued"), &BeltLinesNative::tick_queued);
	ClassDB::bind_method(D_METHOD("patch_async", "obs", "until", "chg", "removed", "fresh", "more", "cand", "junctions", "has_junctions", "snap_tick"), &BeltLinesNative::patch_async);
	ClassDB::bind_method(D_METHOD("take_sync_results"), &BeltLinesNative::take_sync_results);
	ClassDB::bind_method(D_METHOD("lines_in", "keys", "xs", "ys", "sx", "sy", "r"), &BeltLinesNative::lines_in);
	ClassDB::bind_method(D_METHOD("lines_in_router", "router", "sx", "sy", "r"), &BeltLinesNative::lines_in_router);
	ClassDB::bind_method(D_METHOD("set_flush_jobs", "on"), &BeltLinesNative::set_flush_jobs);
	ClassDB::bind_method(D_METHOD("set_ef_no_cap", "on"), &BeltLinesNative::set_ef_no_cap);
	ClassDB::bind_method(D_METHOD("get_ef_no_cap"), &BeltLinesNative::get_ef_no_cap);
	ClassDB::bind_method(D_METHOD("set_ef_handback_seed", "on"), &BeltLinesNative::set_ef_handback_seed);
	ClassDB::bind_method(D_METHOD("get_ef_handback_seed"), &BeltLinesNative::get_ef_handback_seed);
	ClassDB::bind_method(D_METHOD("ef_pending"), &BeltLinesNative::ef_pending);
	ClassDB::bind_method(D_METHOD("has_ef_pending"), &BeltLinesNative::has_ef_pending);
	ClassDB::bind_method(D_METHOD("set_worker_priority", "p"), &BeltLinesNative::set_worker_priority);
	ClassDB::bind_method(D_METHOD("set_sampler", "path"), &BeltLinesNative::set_sampler);
	ClassDB::bind_method(D_METHOD("set_hash_log", "path"), &BeltLinesNative::set_hash_log);
	ClassDB::bind_method(D_METHOD("set_capture_coalesce", "ticks"), &BeltLinesNative::set_capture_coalesce);
	ClassDB::bind_method(D_METHOD("get_capture_coalesce"), &BeltLinesNative::get_capture_coalesce);
	ClassDB::bind_method(D_METHOD("take_rule", "tick", "piece"), &BeltLinesNative::take_rule);
	ClassDB::bind_method(D_METHOD("take_hand", "tick", "piece", "piece2", "kind", "count", "within"), &BeltLinesNative::take_hand, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("front_gone", "tick", "piece", "uids"), &BeltLinesNative::front_gone);
	ClassDB::bind_method(D_METHOD("front_present", "tick", "piece", "data"), &BeltLinesNative::front_present);
	ClassDB::bind_method(D_METHOD("rebuild", "tick", "piece", "items"), &BeltLinesNative::rebuild);
	ClassDB::bind_method(D_METHOD("step_to", "tick"), &BeltLinesNative::step_to);
	ClassDB::bind_method(D_METHOD("step_timed", "ticks"), &BeltLinesNative::step_timed);
	ClassDB::bind_method(D_METHOD("rewind", "k"), &BeltLinesNative::rewind);
	ClassDB::bind_method(D_METHOD("items"), &BeltLinesNative::items);
	ClassDB::bind_method(D_METHOD("line_items", "line"), &BeltLinesNative::line_items);
	ClassDB::bind_method(D_METHOD("blocks", "line"), &BeltLinesNative::blocks);
	ClassDB::bind_method(D_METHOD("line_count"), &BeltLinesNative::line_count);
	ClassDB::bind_method(D_METHOD("line_of", "piece"), &BeltLinesNative::line_of);
	ClassDB::bind_method(D_METHOD("line_info", "line"), &BeltLinesNative::line_info);
	ClassDB::bind_method(D_METHOD("line_pieces", "line"), &BeltLinesNative::line_pieces);
	ClassDB::bind_method(D_METHOD("order"), &BeltLinesNative::order);
	ClassDB::bind_method(D_METHOD("ledger", "line"), &BeltLinesNative::ledger);
	ClassDB::bind_method(D_METHOD("ledger_ok"), &BeltLinesNative::ledger_ok);
	ClassDB::bind_method(D_METHOD("check_blocks"), &BeltLinesNative::check_blocks);
	ClassDB::bind_method(D_METHOD("invariant_counts"), &BeltLinesNative::invariant_counts);
	ClassDB::bind_method(D_METHOD("state_hash"), &BeltLinesNative::state_hash);
	ClassDB::bind_method(D_METHOD("stats"), &BeltLinesNative::stats);
	ClassDB::bind_method(D_METHOD("set_junctions", "flat"), &BeltLinesNative::set_junctions);
	ClassDB::bind_method(D_METHOD("line_junction", "line"), &BeltLinesNative::line_junction);
	ClassDB::bind_method(D_METHOD("side_index", "unit", "side"), &BeltLinesNative::side_index);
	ClassDB::bind_method(D_METHOD("join_index", "side_key"), &BeltLinesNative::join_index);
	ClassDB::bind_method(D_METHOD("side_count"), &BeltLinesNative::side_count);
	ClassDB::bind_method(D_METHOD("join_count"), &BeltLinesNative::join_count);
	ClassDB::bind_method(D_METHOD("side_info", "side"), &BeltLinesNative::side_info);
	ClassDB::bind_method(D_METHOD("join_info", "join"), &BeltLinesNative::join_info);
	ClassDB::bind_method(D_METHOD("add_fate", "idx", "is_join", "uid", "out", "not_before", "at", "expire"), &BeltLinesNative::add_fate);
	ClassDB::bind_method(D_METHOD("add_hold", "side", "half", "from", "until"), &BeltLinesNative::add_hold);
	ClassDB::bind_method(D_METHOD("end_hold", "side", "half", "until", "all", "cancel_finite"), &BeltLinesNative::end_hold, DEFVAL(false), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("add_join_hold", "join", "from", "until"), &BeltLinesNative::add_join_hold);
	ClassDB::bind_method(D_METHOD("end_join_hold", "join", "until"), &BeltLinesNative::end_join_hold);
	ClassDB::bind_method(D_METHOD("set_side_config", "side", "in_prio", "out_prio", "filter", "mode"), &BeltLinesNative::set_side_config);
	ClassDB::bind_method(D_METHOD("set_side_bits", "side", "out_turn", "last_in", "taught"), &BeltLinesNative::set_side_bits);
	ClassDB::bind_method(D_METHOD("note_front_read", "side", "half", "front"), &BeltLinesNative::note_front_read);
	ClassDB::bind_method(D_METHOD("side_packed_front", "side", "half"), &BeltLinesNative::side_packed_front);
	ClassDB::bind_method(D_METHOD("relabel", "from", "to"), &BeltLinesNative::relabel);
	ClassDB::bind_method(D_METHOD("find_uid", "uid"), &BeltLinesNative::find_uid);
	ClassDB::bind_method(D_METHOD("shift", "tick", "piece", "pos", "amount"), &BeltLinesNative::shift);
	ClassDB::bind_method(D_METHOD("piece_set", "tick", "piece", "items"), &BeltLinesNative::piece_set);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_outprio_simple", "on"), &BeltLinesNative::set_outprio_simple);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_quality_names", "names"), &BeltLinesNative::set_quality_names);
	ClassDB::bind_method(D_METHOD("quality_of", "uid"), &BeltLinesNative::quality_of);
	ClassDB::bind_method(D_METHOD("observe", "obs", "until"), &BeltLinesNative::observe);
	ClassDB::bind_method(D_METHOD("observe_wire_async", "parts", "until"), &BeltLinesNative::observe_wire_async);
	ClassDB::bind_method(D_METHOD("parts_for_v1", "parts", "router", "inject_demote"), &BeltLinesNative::parts_for_v1, DEFVAL(Variant()), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("collect_parts", "parts", "router", "hints_on", "fresh_reads_all"), &BeltLinesNative::collect_parts);
	ClassDB::bind_method(D_METHOD("obs_empty"), &BeltLinesNative::obs_empty);
	ClassDB::bind_method(D_METHOD("observe_collected", "until", "counted"), &BeltLinesNative::observe_collected);
	ClassDB::bind_method(D_METHOD("prepare_demote", "router", "k"), &BeltLinesNative::prepare_demote);
	ClassDB::bind_method(D_METHOD("run_v2_sync", "router", "k", "jn", "outprio_observed", "snap_tick", "patch_mode", "load_reask", "debug_key"), &BeltLinesNative::run_v2_sync);
	ClassDB::bind_method(D_METHOD("run_patch_async", "router", "k", "jn", "outprio_observed", "snap_tick", "load_reask"), &BeltLinesNative::run_patch_async);
	ClassDB::bind_method(D_METHOD("take_sync_results_into", "router"), &BeltLinesNative::take_sync_results_into);
	ClassDB::bind_method(D_METHOD("sched_parts", "parts", "k", "router", "sched_async_on", "put_backdate", "drill_unread_only", "drill_fix_place", "drill_spot_learn", "sched_log_on"), &BeltLinesNative::sched_parts);
	ClassDB::bind_method(D_METHOD("sched_spots_snapshot"), &BeltLinesNative::sched_spots_snapshot);
	ClassDB::bind_method(D_METHOD("set_spots_dirty"), &BeltLinesNative::set_spots_dirty);
	ClassDB::bind_method(D_METHOD("take_sched_log"), &BeltLinesNative::take_sched_log);
	ClassDB::bind_method(D_METHOD("take_results"), &BeltLinesNative::take_results);
	ClassDB::bind_method(D_METHOD("take_counts"), &BeltLinesNative::take_counts);
	ClassDB::bind_method(D_METHOD("take_gre_asks"), &BeltLinesNative::take_gre_asks);
	ClassDB::bind_method(D_METHOD("hrun_stats"), &BeltLinesNative::hrun_stats);
	ClassDB::bind_method(D_METHOD("verify_hrun", "keys", "tick", "state_stack", "kind", "total_n", "front_uid", "front_pos", "back_pos"),
			&BeltLinesNative::verify_hrun);
	ClassDB::bind_method(D_METHOD("has_group", "gid"), &BeltLinesNative::has_group);
	ClassDB::bind_method(D_METHOD("group_keys", "gid"), &BeltLinesNative::group_keys);
	ClassDB::bind_method(D_METHOD("group_v2_all", "gid", "router"), &BeltLinesNative::group_v2_all, DEFVAL(Variant()));
	ClassDB::bind_method(D_METHOD("set_inserter", "unit", "px", "py", "dx", "dy", "belt_stack"),
			&BeltLinesNative::set_inserter, DEFVAL(1));
	ClassDB::bind_method(D_METHOD("set_inserter_stack", "unit", "belt_stack"),
			&BeltLinesNative::set_inserter_stack);
	ClassDB::bind_method(D_METHOD("drop_inserter", "unit"), &BeltLinesNative::drop_inserter);
	ClassDB::bind_method(D_METHOD("note_ie_hsw", "unit", "tick", "gone"), &BeltLinesNative::note_ie_hsw, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("hsw_batch", "records", "router", "deltas", "async_on"),
			&BeltLinesNative::hsw_batch, DEFVAL(Variant()), DEFVAL(false), DEFVAL(false));
	ClassDB::bind_method(D_METHOD("hsw_stats"), &BeltLinesNative::hsw_stats);
	ClassDB::bind_method(D_METHOD("set_hsw_take_side", "on"), &BeltLinesNative::set_hsw_take_side);
	ClassDB::bind_method(D_METHOD("set_hsw_take_part", "on"), &BeltLinesNative::set_hsw_take_part);
	ClassDB::bind_method(D_METHOD("set_hsw_put_side", "on"), &BeltLinesNative::set_hsw_put_side);
	ClassDB::bind_method(D_METHOD("set_lockfree_status", "on"), &BeltLinesNative::set_lockfree_status);
	ClassDB::bind_method(D_METHOD("set_debug_key", "key"), &BeltLinesNative::set_debug_key);
	ClassDB::bind_method(D_METHOD("ledger_breaks_nowait"), &BeltLinesNative::ledger_breaks_nowait);
	ClassDB::bind_method(D_METHOD("busy"), &BeltLinesNative::busy);
	ClassDB::bind_method(D_METHOD("idle"), &BeltLinesNative::idle);
	ClassDB::bind_method(D_METHOD("wait"), &BeltLinesNative::wait);
	ClassDB::bind_method(D_METHOD("tick_done"), &BeltLinesNative::tick_done);
	ClassDB::bind_method(D_METHOD("async_stats"), &BeltLinesNative::async_stats);
	ClassDB::bind_method(D_METHOD("set_defer", "on"), &BeltLinesNative::set_defer);
	ClassDB::bind_method(D_METHOD("kick"), &BeltLinesNative::kick);
	ClassDB::bind_method(D_METHOD("set_capture", "draw"), &BeltLinesNative::set_capture);
	ClassDB::bind_method(D_METHOD("wire_stats"), &BeltLinesNative::wire_stats);
	ClassDB::bind_method(D_METHOD("snapshot"), &BeltLinesNative::snapshot);
	ClassDB::bind_method(D_METHOD("rebuild_keep", "pieces", "fresh", "fresh_pieces", "tick"), &BeltLinesNative::rebuild_keep);
	ClassDB::bind_method(D_METHOD("patch", "pieces", "removed", "fresh", "fresh_pieces", "tick"), &BeltLinesNative::patch);
	ClassDB::bind_method(D_METHOD("patch_stats"), &BeltLinesNative::patch_stats);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_patch", "on"), &BeltLinesNative::set_patch);
	ClassDB::bind_method(D_METHOD("canon_hash"), &BeltLinesNative::canon_hash);
	ClassDB::bind_method(D_METHOD("piece_items", "piece"), &BeltLinesNative::piece_items);
	ClassDB::bind_method(D_METHOD("held"), &BeltLinesNative::held);
	ClassDB::bind_method(D_METHOD("place_at", "line", "uid", "tick"), &BeltLinesNative::place_at);
	ClassDB::bind_method(D_METHOD("put_once", "tick", "piece", "pos", "uid", "kind", "stack", "spoil_tick"), &BeltLinesNative::put_once, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("set_compare_only", "on"), &BeltLinesNative::set_compare_only);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_ring_seam", "on"), &BeltLinesNative::set_ring_seam);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_tier_join", "on"), &BeltLinesNative::set_tier_join);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_fill_loaders", "on"), &BeltLinesNative::set_fill_loaders);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_skip_empty", "on"), &BeltLinesNative::set_skip_empty);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_scoped_relabel", "on"), &BeltLinesNative::set_scoped_relabel);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_group_uids", "mode"), &BeltLinesNative::set_group_uids);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_scoped_junctions", "on"), &BeltLinesNative::set_scoped_junctions);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_scoped_events", "on"), &BeltLinesNative::set_scoped_events);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_sched_order", "on"), &BeltLinesNative::set_sched_order);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_take_after_walk", "on"), &BeltLinesNative::set_take_after_walk);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_scoped_order", "on"), &BeltLinesNative::set_scoped_order);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_uid_absent", "mode"), &BeltLinesNative::set_uid_absent);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_check_invariants", "mode"), &BeltLinesNative::set_check_invariants);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_check_invariants"), &BeltLinesNative::get_check_invariants);
	ClassDB::bind_method(D_METHOD("set_ledger_check", "on"), &BeltLinesNative::set_ledger_check);
	ClassDB::bind_method(D_METHOD("get_ledger_check"), &BeltLinesNative::get_ledger_check);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_strict_owner", "on"), &BeltLinesNative::set_strict_owner);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_strict_owner"), &BeltLinesNative::get_strict_owner);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_patch_prune", "on"), &BeltLinesNative::set_patch_prune);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_patch_prune"), &BeltLinesNative::get_patch_prune);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_mismatch", "on"), &BeltLinesNative::set_hold_mismatch);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_hold_mismatch"), &BeltLinesNative::get_hold_mismatch);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_return_preflight", "on"), &BeltLinesNative::set_return_preflight);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_return_preflight"), &BeltLinesNative::get_return_preflight);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_drain_loaders", "on"), &BeltLinesNative::set_drain_loaders);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_sink_wall_hold", "on"), &BeltLinesNative::set_sink_wall_hold);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_sink_wall_hold"), &BeltLinesNative::get_sink_wall_hold);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_sink_ext_hold", "on"), &BeltLinesNative::set_sink_ext_hold);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_sink_ext_hold"), &BeltLinesNative::get_sink_ext_hold);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_drain_tier", "on"), &BeltLinesNative::set_drain_tier);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_join_speed", "on"), &BeltLinesNative::set_join_speed);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_tier_join_free", "on"), &BeltLinesNative::set_tier_join_free);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_side_back", "on"), &BeltLinesNative::set_side_back);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_side_step", "on"), &BeltLinesNative::set_side_step);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_front", "on"), &BeltLinesNative::set_hold_front);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_end_all", "on"), &BeltLinesNative::set_hold_end_all);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_since", "on"), &BeltLinesNative::set_hold_since);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_keep_pos", "pos"), &BeltLinesNative::set_hold_keep_pos);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_keep_any", "on"), &BeltLinesNative::set_hold_keep_any);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_gone_all", "on"), &BeltLinesNative::set_gone_all);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_gone_backdate", "on"), &BeltLinesNative::set_gone_backdate);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_trickle", "on"), &BeltLinesNative::set_hold_trickle);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_in_prio_game", "on"), &BeltLinesNative::set_in_prio_game);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_fate_past_hold", "on"), &BeltLinesNative::set_fate_past_hold);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_fate_past_gone_only", "on"), &BeltLinesNative::set_fate_past_gone_only);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_fate_past_one", "on"), &BeltLinesNative::set_fate_past_one);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_must_room", "on"), &BeltLinesNative::set_must_room);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hold_keep_ticks", "n"), &BeltLinesNative::set_hold_keep_ticks);
	ClassDB::bind_method(D_METHOD("set_sink_quiet", "ticks"), &BeltLinesNative::set_sink_quiet);
	ClassDB::bind_method(D_METHOD("set_shift_tail", "on"), &BeltLinesNative::set_shift_tail);
	ClassDB::bind_method(D_METHOD("set_sink_stand", "on"), &BeltLinesNative::set_sink_stand);
	ClassDB::bind_method(D_METHOD("set_sink_first", "on"), &BeltLinesNative::set_sink_first);
	ClassDB::bind_method(D_METHOD("set_sink_first_held", "on"), &BeltLinesNative::set_sink_first_held);
	ClassDB::bind_method(D_METHOD("set_stand_hold", "on"), &BeltLinesNative::set_stand_hold);
	ClassDB::bind_method(D_METHOD("set_stand_early", "on"), &BeltLinesNative::set_stand_early);
	ClassDB::bind_method(D_METHOD("set_quiet_redo", "on"), &BeltLinesNative::set_quiet_redo);
	ClassDB::bind_method(D_METHOD("set_quiet_after", "ticks"), &BeltLinesNative::set_quiet_after);
	ClassDB::bind_method(D_METHOD("set_shift_run", "on"), &BeltLinesNative::set_shift_run);
	ClassDB::bind_method(D_METHOD("set_ring_shift", "mode"), &BeltLinesNative::set_ring_shift);
	ClassDB::bind_method(D_METHOD("set_bus_fix", "mask"), &BeltLinesNative::set_bus_fix);
	ClassDB::bind_method(D_METHOD("set_sink_start_free", "on"), &BeltLinesNative::set_sink_start_free);
	ClassDB::bind_method(D_METHOD("set_sink_guess_backdate", "on"), &BeltLinesNative::set_sink_guess_backdate);
	ClassDB::bind_method(D_METHOD("set_sink_trace", "path"), &BeltLinesNative::set_sink_trace);
	ClassDB::bind_method(D_METHOD("set_packed_quiet", "n"), &BeltLinesNative::set_packed_quiet);
	ClassDB::bind_method(D_METHOD("get_packed_quiet"), &BeltLinesNative::get_packed_quiet);
	ClassDB::bind_method(D_METHOD("set_shift_quiet", "n"), &BeltLinesNative::set_shift_quiet);
	ClassDB::bind_method(D_METHOD("get_shift_quiet"), &BeltLinesNative::get_shift_quiet);
	ClassDB::bind_method(D_METHOD("set_wall_quiet", "n"), &BeltLinesNative::set_wall_quiet);
	ClassDB::bind_method(D_METHOD("get_wall_quiet"), &BeltLinesNative::get_wall_quiet);
	ClassDB::bind_method(D_METHOD("set_shift_no_overlap", "on"), &BeltLinesNative::set_shift_no_overlap);
	ClassDB::bind_method(D_METHOD("get_shift_no_overlap"), &BeltLinesNative::get_shift_no_overlap);
	ClassDB::bind_method(D_METHOD("set_whole_carry_guard", "on"), &BeltLinesNative::set_whole_carry_guard);
	ClassDB::bind_method(D_METHOD("get_whole_carry_guard"), &BeltLinesNative::get_whole_carry_guard);
	ClassDB::bind_method(D_METHOD("set_sink_shift_cap", "on"), &BeltLinesNative::set_sink_shift_cap);
	ClassDB::bind_method(D_METHOD("get_sink_shift_cap"), &BeltLinesNative::get_sink_shift_cap);
	ClassDB::bind_method(D_METHOD("set_sink_shift_rehold", "on"), &BeltLinesNative::set_sink_shift_rehold);
	ClassDB::bind_method(D_METHOD("get_sink_shift_rehold"), &BeltLinesNative::get_sink_shift_rehold);
	ClassDB::bind_method(D_METHOD("set_sink_mid_free", "on"), &BeltLinesNative::set_sink_mid_free);
	ClassDB::bind_method(D_METHOD("get_sink_mid_free"), &BeltLinesNative::get_sink_mid_free);
	ClassDB::bind_method(D_METHOD("set_row_flow_bp", "on"), &BeltLinesNative::set_row_flow_bp);
	ClassDB::bind_method(D_METHOD("get_row_flow_bp"), &BeltLinesNative::get_row_flow_bp);
	ClassDB::bind_method(D_METHOD("set_cross_piece_ask", "on"), &BeltLinesNative::set_cross_piece_ask);
	ClassDB::bind_method(D_METHOD("get_cross_piece_ask"), &BeltLinesNative::get_cross_piece_ask);
	ClassDB::bind_method(D_METHOD("set_rw_coalesce", "on"), &BeltLinesNative::set_rw_coalesce);
	ClassDB::bind_method(D_METHOD("get_rw_coalesce"), &BeltLinesNative::get_rw_coalesce);
	ClassDB::bind_method(D_METHOD("set_pc_escalate", "on"), &BeltLinesNative::set_pc_escalate);
	ClassDB::bind_method(D_METHOD("get_pc_escalate"), &BeltLinesNative::get_pc_escalate);
	ClassDB::bind_method(D_METHOD("set_temp_ttl", "ticks"), &BeltLinesNative::set_temp_ttl);
	ClassDB::bind_method(D_METHOD("get_temp_ttl"), &BeltLinesNative::get_temp_ttl);
	ClassDB::bind_method(D_METHOD("set_hidden_gap", "on"), &BeltLinesNative::set_hidden_gap);
	ClassDB::bind_method(D_METHOD("get_hidden_gap"), &BeltLinesNative::get_hidden_gap);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("set_hidden_gap_ok", "on"), &BeltLinesNative::set_hidden_gap_ok);
	ClassDB::bind_static_method("BeltLinesNative", D_METHOD("get_hidden_gap_ok"), &BeltLinesNative::get_hidden_gap_ok);
	ClassDB::bind_method(D_METHOD("set_ew_budget", "on"), &BeltLinesNative::set_ew_budget);
	ClassDB::bind_method(D_METHOD("get_ew_budget"), &BeltLinesNative::get_ew_budget);
	ClassDB::bind_method(D_METHOD("set_creep_budget", "on"), &BeltLinesNative::set_creep_budget);
	ClassDB::bind_method(D_METHOD("set_edge_names", "on"), &BeltLinesNative::set_edge_names);
	ClassDB::bind_method(D_METHOD("set_cross_kept", "on"), &BeltLinesNative::set_cross_kept);
	ClassDB::bind_method(D_METHOD("set_cross_date", "on"), &BeltLinesNative::set_cross_date);
	ClassDB::bind_method(D_METHOD("set_drawn_tick", "tick"), &BeltLinesNative::set_drawn_tick);
	ClassDB::bind_method(D_METHOD("get_creep_budget"), &BeltLinesNative::get_creep_budget);
	ClassDB::bind_method(D_METHOD("set_packed_no_dup", "on"), &BeltLinesNative::set_packed_no_dup);
	ClassDB::bind_method(D_METHOD("get_packed_no_dup"), &BeltLinesNative::get_packed_no_dup);
	ClassDB::bind_method(D_METHOD("set_same_line_keep", "on"), &BeltLinesNative::set_same_line_keep);
	ClassDB::bind_method(D_METHOD("get_same_line_keep"), &BeltLinesNative::get_same_line_keep);
	ClassDB::bind_method(D_METHOD("set_ring_wrap", "on"), &BeltLinesNative::set_ring_wrap);
	ClassDB::bind_method(D_METHOD("get_ring_wrap"), &BeltLinesNative::get_ring_wrap);
	ClassDB::bind_method(D_METHOD("take_check_same"), &BeltLinesNative::take_check_same);
	ClassDB::bind_method(D_METHOD("set_row_mid", "n"), &BeltLinesNative::set_row_mid);
	ClassDB::bind_method(D_METHOD("get_row_mid"), &BeltLinesNative::get_row_mid);
	ClassDB::bind_method(D_METHOD("set_row_since_max", "n"), &BeltLinesNative::set_row_since_max);
	ClassDB::bind_method(D_METHOD("set_asks_each_job", "on"), &BeltLinesNative::set_asks_each_job);
	ClassDB::bind_method(D_METHOD("get_asks_each_job"), &BeltLinesNative::get_asks_each_job);
	ClassDB::bind_method(D_METHOD("get_row_since_max"), &BeltLinesNative::get_row_since_max);
	ClassDB::bind_method(D_METHOD("set_put_backdate", "on"), &BeltLinesNative::set_put_backdate);
	ClassDB::bind_method(D_METHOD("set_new_backdate", "ticks"), &BeltLinesNative::set_new_backdate);
	ClassDB::bind_method(D_METHOD("set_new_backdate_any", "any"), &BeltLinesNative::set_new_backdate_any);
	ClassDB::bind_method(D_METHOD("set_new_backdate_batch", "on"), &BeltLinesNative::set_new_backdate_batch);
	ClassDB::bind_method(D_METHOD("set_put_spots", "flat"), &BeltLinesNative::set_put_spots);
	ClassDB::bind_method(D_METHOD("set_shift_keep", "on"), &BeltLinesNative::set_shift_keep);
	ClassDB::bind_method(D_METHOD("set_rewrite_log_on", "on"), &BeltLinesNative::set_rewrite_log_on);
	ClassDB::bind_method(D_METHOD("get_rewrite_log_on"), &BeltLinesNative::get_rewrite_log_on);
	ClassDB::bind_method(D_METHOD("take_rewrites"), &BeltLinesNative::take_rewrites);
}

// ---------------------------------------------------------------------------------- async (--belt-v2-async)

// (v2-worker-cost, testing) --belt-v2-sampler=<file>: the worker thread sampled every millisecond into <file>
// (native_sampler.h); from the worker's start, or at once when it runs.
void BeltLinesNative::set_sampler(const String &path) {
	sampler_path_ = path.utf8().get_data();
	sampler_start();
}

void BeltLinesNative::set_hash_log(const String &path) {
	sync();
	if (hash_log_) {
		std::fclose(hash_log_);
		hash_log_ = nullptr;
	}
	if (!path.is_empty()) {
		hash_log_ = std::fopen(path.utf8().get_data(), "wb");
	}
}

void BeltLinesNative::sampler_start() {
	if (sampler_path_.empty() || !worker_.joinable()) {
		return;
	}
	if (!sampler_) {
		sampler_ = std::make_unique<belt_sampler::Sampler>();
	}
	if (!sampler_->running()) {
		sampler_->start(reinterpret_cast<void *>(worker_.native_handle()), sampler_path_);
	}
}

BeltLinesNative::BeltLinesNative() {
	static bool cli_parsed = false;
	if (!cli_parsed) {
		cli_parsed = true;
		OS *os = OS::get_singleton();
		if (os != nullptr) {
			auto scan_args = [](const PackedStringArray &args) {
				for (int64_t i = 0; i < args.size(); ++i) {
					const String &a = args[i];
					if (a == "--belt-v2-check-invariants=off") {
						Engine::check_invariants_mode = 0;
					} else if (a == "--belt-v2-check-invariants=count") {
						Engine::check_invariants_mode = 1;
					} else if (a == "--belt-v2-check-invariants=assert") {
						Engine::check_invariants_mode = 2;
					} else if (a == "--belt-v2-strict-owner=off") {
						Engine::strict_owner = false;
					} else if (a == "--belt-v2-strict-owner=on") {
						Engine::strict_owner = true;
					} else if (a == "--belt-v2-temp-back=off") {
						Engine::temp_back_off = true;
					} else if (a == "--belt-v2-temp-back=on") {
						Engine::temp_back_off = false;
					} else if (a == "--belt-v2-uid-absent=scan") {
						Engine::uid_absent_mode = 0;
					} else if (a == "--belt-v2-uid-absent=skip") {
						Engine::uid_absent_mode = 1;
					} else if (a == "--belt-v2-uid-absent=verify") {
						Engine::uid_absent_mode = 2;
					} else if (a == "--belt-v2-patch-prune=off") {
						Engine::patch_prune = false;
					} else if (a == "--belt-v2-patch-prune=on") {
						Engine::patch_prune = true;
					} else if (a == "--belt-v2-hold-mismatch=off") {
						Engine::hold_mismatch = false;
					} else if (a == "--belt-v2-hold-mismatch=on") {
						Engine::hold_mismatch = true;
					} else if (a == "--belt-v2-return-preflight=off") {
						Engine::return_preflight = false;
					} else if (a == "--belt-v2-return-preflight=on") {
						Engine::return_preflight = true;
					}
				}
			};
			scan_args(os->get_cmdline_args());
			scan_args(os->get_cmdline_user_args());
		}
	}
}

BeltLinesNative::~BeltLinesNative() {
	if (sampler_) {
		sampler_->stop();
	}
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		stop_ = true;
	}
	q_cv_.notify_all();
	if (worker_.joinable()) {
		worker_.join();
	}
	if (hash_log_) {
		std::fclose(hash_log_);
		hash_log_ = nullptr;
	}
}

void BeltLinesNative::sync() const {
	if (!async_used_) {
		return;
	}
	if (lockfree_status_ ? staged_n_.load(std::memory_order_acquire) > 0 : !staged_.empty()) {
		const_cast<BeltLinesNative *>(this)->kick();
	}
	std::unique_lock<std::mutex> lk(q_mx_);
	if (pending_ > 0) {
		const auto t0 = std::chrono::steady_clock::now();
		q_cv_.wait(lk, [this] { return pending_ == 0; });
		waits_++;
		wait_us_ += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count());
	}
	if (!pre_sched_.empty() || pre_has_spots_) {
		// (schedule_async's, queued for a job that never came: applied now, the worker idle)
		BeltLinesNative *self = const_cast<BeltLinesNative *>(this);
		const auto ta = std::chrono::steady_clock::now();
		applies_++;
		if (pre_has_spots_) {
			self->put_spots_now(pre_spots_.data(), int64_t(pre_spots_.size()));
		}
		sched_dropped_ += self->schedule_now(pre_sched_.data(), int64_t(pre_sched_.size()), true);
		pre_sched_.clear();
		pre_ef_count_ = 0;
		pre_spots_.clear();
		pre_has_spots_ = false;
		self->done_tick_.store(eng.tick(), std::memory_order_release);
		sync_status_locked();
		apply_us_ += int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - ta).count());
	}
}

bool BeltLinesNative::busy() const {
	if (!async_used_) {
		return false;
	}
	if (lockfree_status_) {
		return busy_n_.load(std::memory_order_acquire) > 0;
	}
	std::lock_guard<std::mutex> lk(q_mx_);
	// (staged jobs count: sync() would kick them and wait, so a caller asking "busy?" before a call that syncs must
	// hear yes; the join's `tick()` in process() sat 568-801 ms in a staged first job)
	return pending_ > 0 || !staged_.empty();
}

void BeltLinesNative::wait() { sync(); }

// Nothing queued, running or staged for the worker, and no schedule waiting for the next sync(): wait() then returns
// at once (the drawing's first attach asks, so the main thread never sits in sync() on the join's first big job).
bool BeltLinesNative::idle() const {
	if (!async_used_) {
		return true;
	}
	if (lockfree_status_) {
		return busy_n_.load(std::memory_order_acquire) == 0 && !has_pre_.load(std::memory_order_acquire);
	}
	std::lock_guard<std::mutex> lk(q_mx_);
	return pending_ == 0 && staged_.empty() && pre_sched_.empty() && !pre_has_spots_;
}

int64_t BeltLinesNative::tick_done() const {
	if (lockfree_status_) {
		return done_tick_.load(std::memory_order_acquire);
	}
	if (!busy()) {
		return eng.tick();
	}
	return done_tick_.load();
}

// One update's wire fields, observed as belt_v2_adapter.gd's _collect() makes them (every record of a piece the engine
// has, in the parts' order: sl, gr, ew, pc with pu's ids), stepped to `until`, on the worker. The main thread goes on.
// A part's `qu` for the engine's splitter filters with a quality rule. Main thread; the book has its own lock (the
// worker reads it at crossings), and an item's quality never changes, so writing it before the part's job runs is safe.
void BeltLinesNative::note_qualities(const Dictionary &m) {
	if (quality_names_.empty() || !m.has("qu") || m["qu"].get_type() != Variant::ARRAY) {
		return;
	}
	const Array qu = m["qu"];
	std::lock_guard<std::mutex> lk(eng.quality_book->mx);
	if (eng.quality_book->of.size() > 65536) {
		eng.quality_book->of.clear();
	}
	for (int64_t qi = 0; qi + 1 < qu.size(); qi += 2) {
		const std::string name(String(qu[qi + 1]).utf8().get_data());
		for (size_t i = 0; i < quality_names_.size(); ++i) {
			if (quality_names_[i] == name) {
				eng.quality_book->of[uint64_t(int64_t(qu[qi]))] = uint8_t(i);
				break;
			}
		}
	}
}

int BeltLinesNative::quality_of(int64_t uid) const {
	std::lock_guard<std::mutex> lk(eng.quality_book->mx);
	const auto it = eng.quality_book->of.find(uint64_t(uid));
	return it == eng.quality_book->of.end() ? -1 : int(it->second);
}

void BeltLinesNative::observe_wire_async(const Array &parts, int64_t until) {
	Job j;
	j.until = until;
	auto vec = [](const Variant &v, std::vector<int64_t> &out) {
		out.clear();
		if (v.get_type() == Variant::PACKED_INT64_ARRAY) {
			const PackedInt64Array a = v;
			out.resize(size_t(a.size()));
			if (a.size() > 0) {
				std::memcpy(out.data(), a.ptr(), size_t(a.size()) * sizeof(int64_t));
			}
		} else if (v.get_type() == Variant::ARRAY) {
			const Array a = v;
			out.resize(size_t(a.size()));
			for (int64_t i = 0; i < a.size(); ++i) {
				out[size_t(i)] = int64_t(a[i]);
			}
		} else if (v.get_type() == Variant::PACKED_INT32_ARRAY) {
			const PackedInt32Array a = v;
			out.resize(size_t(a.size()));
			for (int64_t i = 0; i < a.size(); ++i) {
				out[size_t(i)] = a[i];
			}
		} else if (v.get_type() == Variant::PACKED_FLOAT64_ARRAY) {
			const PackedFloat64Array a = v;
			out.resize(size_t(a.size()));
			for (int64_t i = 0; i < a.size(); ++i) {
				out[size_t(i)] = int64_t(a[i]);
			}
		}
	};
	for (int64_t i = 0; i < parts.size(); ++i) {
		const Dictionary m = parts[i];
		note_qualities(m);
		WirePart w;
		w.k = m.has("k") ? int64_t(m["k"]) : 0;
		vec(m.get("dl", Variant()), w.dl);
		vec(m.get("lg", Variant()), w.lg);
		vec(m.get("gh", Variant()), w.gh);
		if (!w.dl.empty() || !w.lg.empty()) {
			ingest_lg_part(w.k, w.dl, w.lg);
		}
		if (!w.gh.empty()) {
			append_gh_obs(w.gh, nullptr, nullptr, w.gh_obs);
		}
		vec(m.get("sl", Variant()), w.sl);
		vec(m.get("gr", Variant()), w.gr);
		vec(m.get("ew", Variant()), w.ew);
		vec(m.get("pc", Variant()), w.pc);
		vec(m.get("pu", Variant()), w.pu);
		vec(m.get("pf", Variant()), w.pf);
		vec(m.get("sx", Variant()), w.sx);
		vec(m.get("sh", Variant()), w.sh);
		vec(m.get("sp", Variant()), w.sp);
		j.parts.push_back(std::move(w));
	}
	if (cap_id_ != 0) {
		j.cap = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
	}
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (!worker_.joinable()) {
			worker_ = std::thread([this] { worker_loop(); });
			sampler_start();
		}
		async_used_ = true;
		if (pending_ == 0) {
			done_tick_.store(eng.tick(), std::memory_order_release); // (the worker is idle: the tick the drawing may use until this job ends)
		}
		pending_++;
		last_until_ = until;
		j.sched.swap(pre_sched_);
		pre_sched_.clear();
		pre_ef_count_ = 0;
		j.spots.swap(pre_spots_);
		pre_spots_.clear();
		j.has_spots = pre_has_spots_;
		pre_has_spots_ = false;
		if (defer_) {
			staged_.push_back(std::move(j));
			sync_status_locked();
			return;
		}
		jobs_.push_back(std::move(j));
		sync_status_locked();
	}
	q_cv_.notify_all();
}

void BeltLinesNative::set_defer(bool on) {
	if (!on) {
		kick();
	}
	defer_ = on;
}

void BeltLinesNative::kick() {
	if (lockfree_status_ && staged_n_.load(std::memory_order_acquire) == 0) {
		return;
	}
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (staged_.empty()) {
			return;
		}
		while (!staged_.empty()) {
			jobs_.push_back(std::move(staged_.front()));
			staged_.pop_front();
		}
		sync_status_locked();
	}
	q_cv_.notify_all();
}

void BeltLinesNative::set_capture(Object *draw) {
	sync();
	BeltLinesDrawNative *d = Object::cast_to<BeltLinesDrawNative>(draw);
	cap_id_ = d ? uint64_t(d->get_instance_id()) : 0;
	if (d) {
		d->note_capture_owner(uint64_t(get_instance_id()));
	}
}

void BeltLinesNative::detach_capture(uint64_t draw_id) {
	if (cap_id_ != draw_id) {
		return;
	}
	sync(); // (queued and running jobs hold the raw pointer: all done before it is forgotten)
	cap_id_ = 0;
}

// The flat observations of a job's parts (the adapter's _collect(), records of pieces the engine has).
void BeltLinesNative::job_obs(const Job &j, std::vector<int64_t> &obs) const {
	obs.clear();
	for (const WirePart &w : j.parts) {
		if (!w.sp.empty()) {
			obs.push_back(OBS_SPOIL);
			obs.push_back(int64_t(w.sp.size() / 2));
			obs.push_back(0);
			obs.insert(obs.end(), w.sp.begin(), w.sp.end());
		}
		const std::vector<int64_t> &sl = w.sl;
		size_t i = 0;
		while (i + 2 < sl.size()) {
			const int64_t key = sl[i], t = sl[i + 1], cnt = sl[i + 2];
			if (!wirecount::fits(cnt, int64_t(i + 3), int64_t(sl.size()), 4)) {
				break;
			}
			const size_t end = i + 3 + size_t(cnt) * 4;
			if (eng.piece_index(key) >= 0) {
				obs.push_back(OBS_READ);
				obs.push_back(key);
				obs.push_back(t);
				obs.push_back(cnt);
				obs.insert(obs.end(), sl.begin() + int64_t(i + 3), sl.begin() + int64_t(end));
			}
			i = end;
		}
		const std::vector<int64_t> &gr = w.gr;
		i = 0;
		while (i + 5 < gr.size()) {
			const int64_t t = gr[i + 1], key = gr[i + 4], cnt = gr[i + 5];
			if (!wirecount::fits(cnt, int64_t(i + 6), int64_t(gr.size()), 4)) {
				break;
			}
			const size_t end = i + 6 + size_t(cnt) * 4;
			if (eng.piece_index(key) >= 0) {
				obs.push_back(OBS_READ);
				obs.push_back(key);
				obs.push_back(t);
				obs.push_back(cnt);
				obs.insert(obs.end(), gr.begin() + int64_t(i + 6), gr.begin() + int64_t(end));
			}
			i = end;
		}
		const std::vector<int64_t> &ew = w.ew;
		for (size_t q = 0; q + 3 < ew.size(); q += 4) {
			if (eng.piece_index(ew[q]) >= 0) {
				obs.push_back(OBS_WALL);
				obs.insert(obs.end(), ew.begin() + int64_t(q), ew.begin() + int64_t(q + 4));
			}
		}
		const std::vector<int64_t> &pc = w.pc;
		if (pc.size() >= 5) {
			job_obs_ids_.clear();
			for (size_t q = 0; q + 2 < w.pu.size(); q += 3) {
				job_obs_ids_[w.pu[q]].push_back({ w.pu[q + 1], w.pu[q + 2] });
			}
			std::unordered_map<int64_t, int32_t> pc_total, pc_packed;
			for (size_t q = 0; q + 4 < pc.size(); q += 5) {
				if (eng.piece_index(pc[q]) < 0) {
					continue;
				}
				pc_total[pc[q]]++;
				if (pc[q + 2] >= 2 && (pc[q + 4] - pc[q + 3]) == (pc[q + 2] - 1) * lines_v2::GAP) {
					pc_packed[pc[q]]++;
				}
			}
			job_obs_pf_map_.clear();
			for (size_t q = 0; q + 4 < w.pf.size(); q += 5) {
				job_obs_pf_map_[w.pf[q]].push_back({ w.pf[q + 1], w.pf[q + 2], w.pf[q + 3], w.pf[q + 4] });
			}
			for (size_t q = 0; q + 4 < pc.size(); q += 5) {
				if (eng.piece_index(pc[q]) < 0) {
					continue;
				}
				const auto pu_pair = pop_pu_for_pc(job_obs_ids_, pc[q], pc[q + 2], pc[q + 3], pc[q + 4],
						pc_total, pc_packed, wst.pc_escalate);
				const JobObsPfEntry *matched_pf = nullptr;
				auto pit = job_obs_pf_map_.find(pc[q]);
				if (pit != job_obs_pf_map_.end()) {
					for (const JobObsPfEntry &pe : pit->second) {
						if (pe.tick == pc[q + 1]) {
							matched_pf = &pe;
							break;
						}
					}
				}
				obs.push_back(matched_pf ? OBS_CHECK_EX : OBS_CHECK);
				obs.insert(obs.end(), pc.begin() + int64_t(q), pc.begin() + int64_t(q + 5));
				obs.push_back(pu_pair.first);
				obs.push_back(pu_pair.second);
				if (matched_pf) {
					obs.push_back(matched_pf->total);
					obs.push_back(matched_pf->mid_pos);
					obs.push_back(matched_pf->hash);
				}
			}
		}
		// (M2) crossing hints and packed rows of splitter sides on v2 (hello `sxp`: a record with out0 -1 is a packed row),
		// then `sh` (a splitter input found as its last read left it); after the reads, so a read of an input at one tick
		// comes before the evidence of it
		if (!wst.junc.empty() && wst.hints) {
			const std::vector<int64_t> &sx = w.sx;
			for (size_t q = 0; q + 6 < sx.size(); q += 7) {
				const int64_t sk = sx[q] * 2 + sx[q + 1];
				if (!wst.jside.count(sk)) {
					continue;
				}
				if (sx[q + 3] == -1) {
					obs.push_back(OBS_ROW);
					obs.push_back(sk);
					obs.push_back(sx[q + 2]);
					obs.push_back(sx[q + 4]);
					obs.push_back(sx[q + 5]);
					obs.push_back(sx[q + 6]);
				} else {
					obs.push_back(OBS_HINT);
					obs.push_back(sk);
					obs.push_back(sx[q + 2]);
					obs.push_back(sx[q + 3]);
					obs.push_back(sx[q + 4]);
					obs.push_back(sx[q + 5]);
					obs.push_back(sx[q + 6]);
				}
			}
			const std::vector<int64_t> &sh = w.sh;
			for (size_t q = 0; q + 1 < sh.size(); q += 2) {
				auto jr = wst.jrole.find(sh[q]);
				if (jr != wst.jrole.end() && jr->second.second <= 1) {
					obs.push_back(OBS_HELD);
					obs.push_back(sh[q]);
					obs.push_back(sh[q + 1]);
				}
			}
		}
		if (!w.gh_obs.empty()) {
			obs.insert(obs.end(), w.gh_obs.begin(), w.gh_obs.end());
		}
	}
}

void BeltLinesNative::worker_loop() {
	std::vector<int64_t> obs, out;
	int prio_set = 0;
	for (;;) {
		Job j;
		{
			std::unique_lock<std::mutex> lk(q_mx_);
			q_cv_.wait(lk, [this] { return stop_ || !jobs_.empty(); });
			if (stop_) {
				return;
			}
			j = std::move(jobs_.front());
			jobs_.pop_front();
		}
		const int prio = worker_prio_.load();
		if (prio != prio_set) {
			prio_set = prio;
#ifdef _WIN32
			SetThreadPriority(GetCurrentThread(), prio); // (THREAD_PRIORITY_*: -2 lowest, 0 normal)
#endif
		}
		const auto t0 = std::chrono::steady_clock::now();
		if (j.has_spots) {
			put_spots_now(j.spots.data(), int64_t(j.spots.size()));
		}
		if (!j.sched.empty()) {
			const int dr = schedule_now(j.sched.data(), int64_t(j.sched.size()), true);
			std::lock_guard<std::mutex> lk(q_mx_);
			sched_dropped_ += dr;
		}
		std::unique_lock<std::mutex> tables; // (a sync job: the drawing's tables held throughout)
		if (j.sync && j.cap) {
			tables = std::unique_lock<std::mutex>(j.cap->tables_mutex());
			j.cap->apply_pending_locked(); // (--belt-v2-defer-setters: the main thread's setters queued while it was held)
		}
		if (!j.sync && !j.flush) {
			job_obs(j, obs);
		}
		const auto t1 = std::chrono::steady_clock::now();
		if (j.flush) {
			out.clear();
		} else if (j.sync) {
			job_sync(j, out);
		} else if (eng.lines.size() > 0 || !obs.empty()) {
			Wire::observe(eng, obs.data(), int64_t(obs.size()), j.until, out, wst);
			eng.check_invariants_if_enabled();
			refresh_split_diag_snap();
		} else {
			out.clear();
			if (eng.tick() < j.until) {
				eng.step_to(j.until);
			}
			refresh_split_diag_snap();
		}
		const auto t2 = std::chrono::steady_clock::now();
		record_hrun_outcomes(out);
		uint64_t out_h = 1469598103934665603ULL;
		if (hash_log_) {
			for (int64_t v : out) {
				out_h = (out_h ^ uint64_t(v)) * 1099511628211ULL;
			}
		}
		const bool use_tally = debug_key_.load(std::memory_order_acquire) < 0;
		int64_t loc_tally[13] = {};
		std::vector<int64_t> loc_diff;
		std::vector<int64_t> loc_same;
		bool has_tally = false;
		if (use_tally && !out.empty()) {
			has_tally = true;
			tally_obs_vec(out, loc_tally, loc_diff, wst.pc_escalate ? &loc_same : nullptr);
			out.clear();
		}
		const bool ledger_audit = (Engine::check_invariants_mode != 0) || ledger_check_.load(std::memory_order_acquire) || hash_log_ != nullptr;
		const bool ok = ledger_audit ? eng.ledger_ok() : true;
		bool cap_skip = false;
		const int coal = cap_coalesce_.load(std::memory_order_relaxed);
		const int64_t ct = j.cap ? j.cap->captured_tick() : INT64_MIN;
		if (j.cap && !j.sync && coal > 0) {
			// (--belt-v2-capture-coalesce) the next queued plain job captures this one's ticks with its own, as long as
			// its capture still reaches back to the tables' tick inside the rewind ring (capture_impl lays T - held at most)
			const int64_t lim = std::min<int64_t>(coal, int64_t(eng.window()) - 4);
			std::lock_guard<std::mutex> lk(q_mx_);
			if (!jobs_.empty() && ct > INT64_MIN / 2) {
				const Job &nx = jobs_.front();
				cap_skip = nx.cap == j.cap && ((!nx.sync && !nx.flush && nx.until - ct <= lim && nx.until >= eng.tick())
						|| (j.flush && nx.sync));
			}
			if (cap_skip) {
				caps_skipped_++;
			}
		}
		const int64_t ef_cap_lim = std::max<int64_t>(coal, 24);
		const bool ef_no_cap = ef_no_cap_.load(std::memory_order_acquire) && j.flush && !j.has_spots && sched_is_bg_only(j.sched) &&
				(ct > INT64_MIN / 2 && eng.tick() - ct < ef_cap_lim);
		if (j.cap && !cap_skip && !ef_no_cap) {
			if (j.sync) {
				j.cap->capture_held(this);
			} else {
				j.cap->capture_from(this);
			}
		}
		if (hash_log_) {
			uint64_t tab_h = 0;
			if (j.cap && !cap_skip && !ef_no_cap) {
				if (tables.owns_lock()) {
					tab_h = j.cap->tables_hash();
				} else {
					std::lock_guard<std::mutex> tl(j.cap->tables_mutex());
					tab_h = j.cap->tables_hash();
				}
			}
			std::fprintf(hash_log_, "%lld %d %lld %lld %llx %llx %llx%c", (long long)hash_jobs_++,
					j.sync ? 2 : (j.flush ? 1 : 0), (long long)j.until, (long long)eng.tick(), (unsigned long long)eng.canon_hash(),
					(unsigned long long)out_h, (unsigned long long)tab_h, 10);
			if ((hash_jobs_ & 31) == 0) {
				std::fflush(hash_log_);
			}
		}
		if (tables.owns_lock()) {
			tables.unlock();
		}
		const auto t3 = std::chrono::steady_clock::now();
		const int64_t us_pre = int64_t(std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count());
		const int64_t us_obs = int64_t(std::chrono::duration_cast<std::chrono::microseconds>(t2 - t1).count());
		const int64_t us_cap = int64_t(std::chrono::duration_cast<std::chrono::microseconds>(t3 - t2).count());
		const int64_t us = int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count());
		{
			std::lock_guard<std::mutex> lk(q_mx_);
			if (use_tally) {
				if (has_tally) {
					for (int k = 0; k < 13; ++k) {
						tally_[k] += loc_tally[k];
					}
					tally_dirty_ = true;
					has_counts_.store(true, std::memory_order_release);
					if (!loc_diff.empty()) {
						differ_q_.push_back(std::move(loc_diff));
					}
					if (!loc_same.empty()) {
						check_same_q_.push_back(std::move(loc_same));
						while (check_same_q_.size() > 4096) {
							check_same_q_.pop_front();
						}
					}
				}
			} else if (!out.empty()) {
				results_q_.push_back(std::move(out));
			}
			if (!ok) {
				ledger_breaks_++;
				ledger_breaks_a_.store(ledger_breaks_, std::memory_order_release);
			}
			if (asks_each_job_) {
				hand_over_asks_locked();
			}
			jobs_done_++;
			job_us_ += us;
			job_pre_us_ += us_pre;
			job_obs_us_ += us_obs;
			job_cap_us_ += us_cap;
			done_tick_.store(eng.tick(), std::memory_order_release);
			int ef_delta = -j.ef_count;
			pending_--;
			if (pending_ == 0 && flush_jobs_on_ && staged_.empty() && (!pre_sched_.empty() || pre_has_spots_)) {
				// (round 13) puts queued for a job that never came: a job of their own now, not the main thread's
				// next sync()
				Job f;
				f.until = eng.tick();
				f.flush = true;
				f.cap = j.cap;
				f.sched.swap(pre_sched_);
				pre_sched_.clear();
				f.ef_count = pre_ef_count_;
				pre_ef_count_ = 0;
				ef_delta += f.ef_count;
				f.spots.swap(pre_spots_);
				pre_spots_.clear();
				f.has_spots = pre_has_spots_;
				pre_has_spots_ = false;
				pending_++;
				last_until_ = f.until;
				flush_jobs_++;
				jobs_.push_back(std::move(f));
			}
			if (ef_delta != 0) {
				ef_pending_.fetch_add(ef_delta, std::memory_order_acq_rel);
			}
			sync_status_locked();
		}
		q_cv_.notify_all();
	}
}

PackedInt64Array BeltLinesNative::take_results() {
	std::deque<std::vector<int64_t>> q;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (results_q_.empty()) {
			return PackedInt64Array();
		}
		q.swap(results_q_);
	}
	size_t total = 0;
	for (const auto &v : q) {
		total += v.size();
	}
	PackedInt64Array r;
	r.resize(int64_t(total));
	int64_t *dst = r.ptrw();
	for (const auto &v : q) {
		if (!v.empty()) {
			std::memcpy(dst, v.data(), v.size() * sizeof(int64_t));
			dst += v.size();
		}
	}
	return r;
}

PackedInt64Array BeltLinesNative::take_counts() {
	if (lockfree_status_ && !has_counts_.load(std::memory_order_acquire)) {
		return PackedInt64Array();
	}
	int64_t t[13];
	int64_t lb = 0;
	std::deque<std::vector<int64_t>> dq;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (!tally_dirty_ && differ_q_.empty()) {
			return PackedInt64Array();
		}
		std::memcpy(t, tally_, sizeof(t));
		std::memset(tally_, 0, sizeof(tally_));
		tally_dirty_ = false;
		has_counts_.store(false, std::memory_order_release);
		dq.swap(differ_q_);
		lb = ledger_breaks_;
	}
	size_t diff_n = 0;
	for (const auto &v : dq) {
		diff_n += v.size();
	}
	PackedInt64Array r;
	r.resize(int64_t(14 + diff_n));
	int64_t *dst = r.ptrw();
	std::memcpy(dst, t, sizeof(t));
	dst[13] = lb;
	dst += 14;
	for (const auto &v : dq) {
		if (!v.empty()) {
			std::memcpy(dst, v.data(), v.size() * sizeof(int64_t));
			dst += v.size();
		}
	}
	return r;
}

void BeltLinesNative::record_hrun_outcomes(const std::vector<int64_t> &out) {
	int64_t chk = 0, pass = 0, fail = 0;
	std::vector<int64_t> gres;
	for (size_t i = 0; i + 4 < out.size(); i += 5) {
		if (out[i] != OBS_HRUN) {
			continue;
		}
		chk++;
		const int64_t outcome = out[i + 3];
		if (outcome == OUT_SAME) {
			pass++;
		} else if (outcome == OUT_DIFFER) {
			fail++;
			gres.push_back(out[i + 1]); // gid
			gres.push_back(out[i + 2]); // tick
		}
	}
	if (chk == 0 && gres.empty()) {
		return;
	}
	std::lock_guard<std::mutex> lk(q_mx_);
	hrun_checked_ += chk;
	hrun_passed_ += pass;
	hrun_failed_ += fail;
	if (!gres.empty()) {
		for (int64_t v : gres) {
			gre_q_.push_back(v);
		}
		hrun_gre_queued_ += int64_t(gres.size() / 2);
		has_gre_.store(true, std::memory_order_release);
	}
}

PackedInt64Array BeltLinesNative::take_gre_asks() {
	if (lockfree_status_ && !has_gre_.load(std::memory_order_acquire)) {
		return PackedInt64Array();
	}
	std::deque<int64_t> q;
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (gre_q_.empty()) {
			has_gre_.store(false, std::memory_order_release);
			return PackedInt64Array();
		}
		q.swap(gre_q_);
		has_gre_.store(false, std::memory_order_release);
	}
	PackedInt64Array out;
	out.resize(int64_t(q.size()));
	int64_t idx = 0;
	for (int64_t v : q) {
		out.set(idx++, v);
	}
	return out;
}

Dictionary BeltLinesNative::hrun_stats() const {
	std::lock_guard<std::mutex> lk(q_mx_);
	Dictionary d;
	d["checked"] = hrun_checked_;
	d["passed"] = hrun_passed_;
	d["failed"] = hrun_failed_;
	d["gre_queued"] = hrun_gre_queued_;
	d["groups"] = int64_t(lg_groups_.size());
	return d;
}

bool BeltLinesNative::verify_hrun(const PackedInt64Array &keys, int64_t tick, int state_stack, int kind, int64_t total_n,
		int64_t front_uid, int front_pos, int back_pos) {
	sync();
	GroupDef g;
	g.keys.reserve(size_t(keys.size()));
	for (int64_t i = 0; i < keys.size(); ++i) {
		g.keys.push_back(keys[i]);
	}
	if (!g.keys.empty()) {
		g.gid = g.keys.front();
	}
	const bool ok = eng.verify_hrun(g, tick, uint8_t(state_stack), int32_t(kind), total_n,
			uint64_t(front_uid), int32_t(front_pos), int32_t(back_pos));
	done_tick_.store(eng.tick(), std::memory_order_release);
	return ok;
}

bool BeltLinesNative::has_group(int64_t gid) const {
	return lg_groups_.count(gid) > 0;
}

PackedInt64Array BeltLinesNative::group_keys(int64_t gid) const {
	PackedInt64Array out;
	auto it = lg_groups_.find(gid);
	if (it == lg_groups_.end()) {
		return out;
	}
	out.resize(int64_t(it->second.keys.size()));
	for (size_t i = 0; i < it->second.keys.size(); ++i) {
		out.set(int64_t(i), it->second.keys[i]);
	}
	return out;
}

bool BeltLinesNative::group_v2_all(int64_t gid, Object *router_obj) const {
	const BeltLaneRouterNative *rt = Object::cast_to<const BeltLaneRouterNative>(router_obj);
	return is_group_v2_owned(gid, rt);
}

void BeltLinesNative::ingest_lg_part(int64_t k, const std::vector<int64_t> &dl, const std::vector<int64_t> &lg) const {
	auto erase_group = [&](int64_t gid) {
		auto it = lg_groups_.find(gid);
		if (it == lg_groups_.end()) {
			return;
		}
		for (int64_t key : it->second.keys) {
			auto lit = lg_lane_to_gid_.find(key);
			if (lit != lg_lane_to_gid_.end() && lit->second == gid) {
				lg_lane_to_gid_.erase(lit);
			}
		}
		lg_groups_.erase(it);
	};
	for (int64_t key : dl) {
		auto lit = lg_lane_to_gid_.find(key);
		if (lit != lg_lane_to_gid_.end()) {
			const int64_t gid = lit->second;
			auto git = lg_groups_.find(gid);
			if (git != lg_groups_.end() && k >= git->second.tick) {
				erase_group(gid);
			}
		}
	}
	size_t i = 0;
	while (i + 3 <= lg.size()) {
		const int64_t gid = lg[i];
		const int64_t fl = lg[i + 1];
		const int64_t n = lg[i + 2];
		if (n < 1 || i + 3 + size_t(n) > lg.size()) {
			break;
		}
		i += 3 + size_t(n);
		auto cur_it = lg_groups_.find(gid);
		bool stale = (cur_it != lg_groups_.end() && k < cur_it->second.tick);
		for (int64_t j = 0; j < n && !stale; ++j) {
			const int64_t key = lg[i - size_t(n) + size_t(j)];
			auto lit = lg_lane_to_gid_.find(key);
			if (lit != lg_lane_to_gid_.end() && lit->second != gid) {
				auto oit = lg_groups_.find(lit->second);
				if (oit != lg_groups_.end() && k < oit->second.tick) {
					stale = true;
				}
			}
		}
		if (stale) {
			continue;
		}
		if (cur_it != lg_groups_.end()) {
			const GroupDef &prev = cur_it->second;
			if (prev.flags == uint8_t(fl) && int64_t(prev.keys.size()) == n &&
					std::equal(prev.keys.begin(), prev.keys.end(), lg.begin() + int64_t(i - size_t(n)))) {
				cur_it->second.tick = k;
				continue;
			}
			erase_group(gid);
		}
		GroupDef g;
		g.gid = gid;
		g.flags = uint8_t(fl);
		g.tick = k;
		g.keys.reserve(size_t(n));
		for (int64_t j = 0; j < n; ++j) {
			const int64_t key = lg[i - size_t(n) + size_t(j)];
			g.keys.push_back(key);
			auto lit = lg_lane_to_gid_.find(key);
			if (lit != lg_lane_to_gid_.end() && lit->second != gid) {
				erase_group(lit->second);
			}
		}
		for (int64_t key : g.keys) {
			lg_lane_to_gid_[key] = gid;
		}
		lg_groups_.emplace(gid, std::move(g));
	}
}

bool BeltLinesNative::is_group_v2_owned(int64_t gid, const BeltLaneRouterNative *rt) const {
	auto is_v2_key = [&](int64_t key) -> bool {
		return rt != nullptr ? rt->has_v2(key) : (eng.piece_index(key) >= 0);
	};
	auto it = lg_groups_.find(gid);
	if (it != lg_groups_.end()) {
		if (it->second.keys.empty()) {
			it->second.v2_all = false;
			return false;
		}
		bool all_v2 = true;
		for (int64_t key : it->second.keys) {
			if (!is_v2_key(key)) {
				all_v2 = false;
				break;
			}
		}
		it->second.v2_all = all_v2;
		return all_v2;
	}
	return is_v2_key(gid);
}

void BeltLinesNative::append_gh_obs(const std::vector<int64_t> &gh, const BeltLaneRouterNative *rt,
		const std::unordered_set<int64_t> *snap_keys, std::vector<int64_t> &obs) const {
	for (size_t i = 0; i + 8 <= gh.size(); i += 8) {
		const int64_t gid = gh[i];
		auto git = lg_groups_.find(gid);
		if (git == lg_groups_.end() || git->second.keys.empty()) {
			continue;
		}
		const GroupDef &g = git->second;
		if (rt != nullptr) {
			bool ok = true;
			for (int64_t key : g.keys) {
				if (!rt->has_v2(key) || (snap_keys != nullptr && snap_keys->count(key) > 0)) {
					ok = false;
					break;
				}
			}
			if (!ok) {
				continue;
			}
		} else if (!g.v2_all) {
			continue;
		}
		obs.push_back(OBS_HRUN);
		obs.push_back(gid);
		obs.push_back(gh[i + 1]); // tick
		obs.push_back(gh[i + 2]); // state_stack
		obs.push_back(gh[i + 3]); // kind
		obs.push_back(gh[i + 4]); // total_n
		obs.push_back(gh[i + 5]); // front_uid
		obs.push_back(gh[i + 6]); // front_pos
		obs.push_back(gh[i + 7]); // back_pos
		obs.push_back(int64_t(g.keys.size()));
		obs.insert(obs.end(), g.keys.begin(), g.keys.end());
	}
}

Dictionary BeltLinesNative::async_stats() const {
	std::lock_guard<std::mutex> lk(q_mx_);
	Dictionary d;
	d["pending"] = pending_;
	d["jobs"] = jobs_done_;
	d["caps_skipped"] = caps_skipped_;
	d["sync_jobs"] = sync_jobs_;
	d["flush_jobs"] = flush_jobs_;
	d["applies"] = applies_;
	d["apply_us"] = apply_us_;
	d["lines_in"] = lin_n_;
	d["lines_in_sync_us"] = lin_sync_us_;
	d["lines_in_us"] = lin_us_;
	d["job_us"] = job_us_;
	d["job_pre_us"] = job_pre_us_;
	d["job_observe_us"] = job_obs_us_;
	d["job_capture_us"] = job_cap_us_;
	d["waits"] = waits_;
	d["wait_us"] = wait_us_;
	d["ledger_breaks"] = ledger_breaks_;
	d["sched_dropped"] = sched_dropped_;
	d["sched_async"] = sched_async_;
	return d;
}

// ---------------------------------------------------------------------------------- v1's parts (--belt-v2-route)

namespace {

// The numbers of a wire list (PackedInt64Array or Array), false when it is neither.
bool wire_list(const Variant &v, std::vector<int64_t> &out) {
	out.clear();
	if (v.get_type() == Variant::PACKED_INT64_ARRAY) {
		const PackedInt64Array a = v;
		out.resize(size_t(a.size()));
		if (a.size() > 0) {
			std::memcpy(out.data(), a.ptr(), size_t(a.size()) * sizeof(int64_t));
		}
		return true;
	}
	if (v.get_type() == Variant::ARRAY) {
		const Array a = v;
		out.resize(size_t(a.size()));
		for (int64_t i = 0; i < a.size(); ++i) {
			out[size_t(i)] = int64_t(a[i]);
		}
		return true;
	}
	return false;
}

PackedInt64Array vec_to_packed(const std::vector<int64_t> &v) {
	PackedInt64Array a;
	a.resize(int64_t(v.size()));
	if (!v.empty()) {
		std::memcpy(a.ptrw(), v.data(), v.size() * sizeof(int64_t));
	}
	return a;
}

} // namespace

Array BeltLinesNative::parts_for_v1(const Array &parts, Object *router_obj, bool inject_demote) const {
	static const char *STRIDED[] = { "lm", "ew", "sh", "pc", "pu", "pf", "dl" };
	static const int STRIDES[] = { 12, 4, 2, 5, 3, 5, 1 };
	const BeltLaneRouterNative *rt = Object::cast_to<const BeltLaneRouterNative>(router_obj);
	const bool have_demote = inject_demote && (!demote_lm_.empty() || !demote_sl_.empty() || !demote_qu_uids_.empty());
	std::vector<int64_t> dl_lst, lg_lst;
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		const int64_t mk = m.has("k") ? int64_t(m["k"]) : 0;
		const bool has_dl = m.has("dl") && wire_list(m["dl"], dl_lst);
		const bool has_lg = m.has("lg") && wire_list(m["lg"], lg_lst);
		if (has_dl || has_lg) {
			if (!has_dl) {
				dl_lst.clear();
			}
			if (!has_lg) {
				lg_lst.clear();
			}
			ingest_lg_part(mk, dl_lst, lg_lst);
			if (has_lg && rt != nullptr) {
				for (size_t gi = 0; gi + 3 <= lg_lst.size();) {
					const int64_t gid = lg_lst[gi];
					const int64_t n = lg_lst[gi + 2];
					if (n < 1 || gi + 3 + size_t(n) > lg_lst.size()) {
						break;
					}
					gi += 3 + size_t(n);
					is_group_v2_owned(gid, rt);
				}
			}
		}
	}
	if (rt != nullptr && rt->v2_count() == 0 && !rt->has_dropped_v2_any() && !have_demote) {
		return parts.duplicate();
	}
	auto is_v2_key = [&](int64_t key) -> bool {
		return rt != nullptr ? rt->has_v2(key) : (eng.piece_index(key) >= 0);
	};
	auto is_dl_dropped = [&](int64_t key) -> bool {
		return rt != nullptr ? (rt->has_v2(key) || rt->has_dropped_v2(key)) : (eng.piece_index(key) >= 0);
	};
	const bool has_js = rt != nullptr ? (rt->jside_count() > 0) : !wst.junc.empty();
	auto is_js = [&](int64_t sk) -> bool {
		return rt != nullptr ? rt->has_jside(sk) : (wst.jside.count(sk) > 0);
	};
	Array out;
	std::vector<int64_t> lst;
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		Dictionary res = m;
		bool copied = false;
		auto ensure_copy = [&]() {
			if (!copied) {
				// godot-cpp 4.5 Dictionary move assignment overwrites res without
				// releasing its reference to the input. Use copy assignment instead.
				const Dictionary filtered = m.duplicate();
				res = filtered;
				copied = true;
			}
		};
		for (int f = 0; f < 7; ++f) {
			const String name = STRIDED[f];
			if (!m.has(name) || !wire_list(m[name], lst)) {
				continue;
			}
			const size_t stride = size_t(STRIDES[f]);
			const bool is_dl = (f == 6);
			bool any = false;
			for (size_t i = 0; i + stride <= lst.size(); i += stride) {
				if (is_dl ? is_dl_dropped(lst[i]) : is_v2_key(lst[i])) {
					any = true;
					break;
				}
			}
			if (!any) {
				continue;
			}
			PackedInt64Array keep;
			for (size_t i = 0; i + stride <= lst.size(); i += stride) {
				if (is_dl ? is_dl_dropped(lst[i]) : is_v2_key(lst[i])) {
					continue;
				}
				for (size_t j = 0; j < stride; ++j) {
					keep.push_back(lst[i + j]);
				}
			}
			ensure_copy();
			res[name] = keep;
		}
		// (M2) crossing hints and rows of splitter sides on v2 (7 integers a record, `unit, side` first)
		if (has_js && m.has("sx") && wire_list(m["sx"], lst)) {
			bool any = false;
			for (size_t i = 0; i + 7 <= lst.size() && !any; i += 7) {
				any = is_js(lst[i] * 2 + lst[i + 1]);
			}
			if (any) {
				PackedInt64Array keep;
				for (size_t i = 0; i + 7 <= lst.size(); i += 7) {
					if (is_js(lst[i] * 2 + lst[i + 1])) {
						continue;
					}
					for (size_t j = 0; j < 7; ++j) {
						keep.push_back(lst[i + j]);
					}
				}
				ensure_copy();
				res["sx"] = keep;
			}
		}
		for (int f = 0; f < 2; ++f) {
			const String name = f == 0 ? "sl" : "gr";
			if (!m.has(name) || !wire_list(m[name], lst)) {
				continue;
			}
			const size_t head = f == 0 ? 3 : 6;
			const size_t key_at = f == 0 ? 0 : 4;
			PackedInt64Array keep;
			bool dropped = false;
			size_t i = 0, kept_from = 0;
			while (i + head - 1 < lst.size()) {
				const int64_t cnt = lst[i + head - 1];
				if (!wirecount::fits(cnt, int64_t(i + head), int64_t(lst.size()), 4)) {
					break;
				}
				const size_t end = i + head + size_t(cnt) * 4;
				if (is_v2_key(lst[i + key_at])) {
					for (size_t j = kept_from; j < i; ++j) {
						keep.push_back(lst[j]);
					}
					kept_from = end;
					dropped = true;
				}
				i = end;
			}
			if (!dropped) {
				continue;
			}
			for (size_t j = kept_from; j < i; ++j) {
				keep.push_back(lst[j]);
			}
			ensure_copy();
			res[name] = keep;
		}
		// Lane groups (`lg`: [gid, flags, n, key x n]), group summaries (`gs`: stride 6), and homogeneous runs
		// (`gh`: stride 8): strip V2-owned groups so V1 belt_groups.gd does not double-process V2 belts while V1 fallback stays intact.
		if (m.has("lg") && wire_list(m["lg"], lst)) {
			PackedInt64Array keep;
			bool dropped = false;
			size_t i = 0, kept_from = 0;
			while (i + 3 <= lst.size()) {
				const int64_t gid = lst[i];
				const int64_t n = lst[i + 2];
				if (n < 1 || i + 3 + size_t(n) > lst.size()) {
					break;
				}
				const size_t end = i + 3 + size_t(n);
				if (is_group_v2_owned(gid, rt)) {
					for (size_t j = kept_from; j < i; ++j) {
						keep.push_back(lst[j]);
					}
					kept_from = end;
					dropped = true;
				}
				i = end;
			}
			if (dropped) {
				for (size_t j = kept_from; j < i; ++j) {
					keep.push_back(lst[j]);
				}
				ensure_copy();
				res["lg"] = keep;
			}
		}
		for (int gf = 0; gf < 2; ++gf) {
			const String gname = gf == 0 ? "gs" : "gh";
			const size_t gstride = gf == 0 ? 6 : 8;
			if (!m.has(gname) || !wire_list(m[gname], lst)) {
				continue;
			}
			bool any = false;
			for (size_t i = 0; i + gstride <= lst.size(); i += gstride) {
				if (is_group_v2_owned(lst[i], rt)) {
					any = true;
					break;
				}
			}
			if (!any) {
				continue;
			}
			PackedInt64Array keep;
			for (size_t i = 0; i + gstride <= lst.size(); i += gstride) {
				if (is_group_v2_owned(lst[i], rt)) {
					continue;
				}
				for (size_t j = 0; j < gstride; ++j) {
					keep.push_back(lst[i + j]);
				}
			}
			ensure_copy();
			res[gname] = keep;
		}
		if (pi == 0 && have_demote) {
			ensure_copy();
			if (!demote_sl_.empty()) {
				PackedInt64Array combined;
				combined.resize(int64_t(demote_sl_.size()));
				std::memcpy(combined.ptrw(), demote_sl_.data(), demote_sl_.size() * sizeof(int64_t));
				if (res.has("sl") && wire_list(res["sl"], lst)) {
					const int64_t old_n = combined.size();
					combined.resize(old_n + int64_t(lst.size()));
					if (!lst.empty()) {
						std::memcpy(combined.ptrw() + old_n, lst.data(), lst.size() * sizeof(int64_t));
					}
				}
				res["sl"] = combined;
			}
			if (!demote_lm_.empty()) {
				PackedInt64Array combined;
				if (res.has("lm") && wire_list(res["lm"], lst)) {
					combined.resize(int64_t(lst.size() + demote_lm_.size()));
					if (!lst.empty()) {
						std::memcpy(combined.ptrw(), lst.data(), lst.size() * sizeof(int64_t));
					}
					std::memcpy(combined.ptrw() + lst.size(), demote_lm_.data(), demote_lm_.size() * sizeof(int64_t));
				} else {
					combined.resize(int64_t(demote_lm_.size()));
					std::memcpy(combined.ptrw(), demote_lm_.data(), demote_lm_.size() * sizeof(int64_t));
				}
				res["lm"] = combined;
			}
			if (!demote_qu_uids_.empty()) {
				Array q;
				if (res.has("qu") && res["qu"].get_type() == Variant::ARRAY) {
					q = Array(res["qu"]).duplicate();
				}
				const size_t qn = std::min(demote_qu_uids_.size(), demote_qu_vals_.size());
				for (size_t qi = 0; qi < qn; ++qi) {
					q.push_back(demote_qu_uids_[qi]);
					q.push_back(demote_qu_vals_[qi]);
				}
				res["qu"] = q;
			}
		}
		out.push_back(res);
	}
	return out;
}

bool BeltLinesNative::collect_parts(const Array &parts, Object *router_obj, bool hints_on, bool fresh_reads_all) {
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	collect_obs_.clear();
	collect_has_sl_.clear();
	collect_fresh_order_.clear();
	collect_fresh_.clear();
	sp_map_.clear();
	if (rt == nullptr) {
		return false;
	}
	std::vector<int64_t> lst, dl_lst, pu_lst, sp_obs;
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		const int64_t mk = m.has("k") ? int64_t(m["k"]) : 0;
		const bool has_dl = m.has("dl") && wire_list(m["dl"], dl_lst);
		const bool has_lg = m.has("lg") && wire_list(m["lg"], lst);
		if (has_dl || has_lg) {
			if (!has_dl) {
				dl_lst.clear();
			}
			if (!has_lg) {
				lst.clear();
			}
			ingest_lg_part(mk, dl_lst, lst);
			if (has_lg) {
				for (size_t gi = 0; gi + 3 <= lst.size();) {
					const int64_t gid = lst[gi];
					const int64_t n = lst[gi + 2];
					if (n < 1 || gi + 3 + size_t(n) > lst.size()) {
						break;
					}
					gi += 3 + size_t(n);
					is_group_v2_owned(gid, rt);
				}
			}
		}
		if (rt->v2_count() > 0 && m.has("qu") && m["qu"].get_type() == Variant::ARRAY) {
			if (qu_map_.size() > 65536) {
				qu_map_.clear();
			}
			const Array qu = m["qu"];
			for (int64_t qi = 0; qi + 1 < qu.size(); qi += 2) {
				qu_map_[int64_t(qu[qi])] = String(qu[qi + 1]);
			}
		}
		note_qualities(m);
		if (m.has("sp") && wire_list(m["sp"], lst)) {
			for (size_t si = 0; si + 1 < lst.size(); si += 2) {
				const uint64_t uid = uint64_t(lst[si]);
				const int64_t spt = lst[si + 1];
				if (uid != 0 && spt > 0) {
					sp_map_[uid] = spt;
				}
			}
		}
	}
	std::unordered_set<int64_t> snap_keys;
	for (int64_t ck : rt->changed_vec()) {
		if (ck != LrOrderedSet::TOMB) {
			snap_keys.insert(ck);
		}
	}
	bool unread_snap_hit = false;
	if (rt->unread_count() > 0) {
		for (int64_t pi = 0; pi < parts.size(); ++pi) {
			const Dictionary m = parts[pi];
			if (m.has("sl") && wire_list(m["sl"], lst)) {
				size_t i = 0;
				while (i + 2 < lst.size()) {
					const int64_t key0 = lst[i];
					const int64_t cnt = lst[i + 2];
					if (!wirecount::fits(cnt, int64_t(i + 3), int64_t(lst.size()), 4)) {
						break;
					}
					if (rt->has_unread(key0) && rt->has_v2(key0)) {
						snap_keys.insert(key0);
						unread_snap_hit = true;
					}
					i += 3 + size_t(cnt) * 4;
				}
			}
		}
	}
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		if (m.has("sl") && wire_list(m["sl"], lst)) {
			size_t i = 0;
			while (i + 2 < lst.size()) {
				const int64_t key = lst[i];
				const int64_t t = lst[i + 1];
				const int64_t cnt = lst[i + 2];
				if (!wirecount::fits(cnt, int64_t(i + 3), int64_t(lst.size()), 4)) {
					break;
				}
				const size_t end = i + 3 + size_t(cnt) * 4;
				collect_has_sl_.insert(key);
				if (rt->has_v2(key)) {
					if (snap_keys.count(key) > 0) {
						std::vector<int64_t> its;
						its.reserve(size_t(cnt) * 6);
						for (int64_t j = 0; j < cnt; ++j) {
							const size_t o = i + 3 + size_t(j) * 4;
							const uint64_t uid = uint64_t(lst[o]);
							int64_t spt = 0;
							if (!sp_map_.empty()) {
								auto sit = sp_map_.find(uid);
								if (sit != sp_map_.end()) {
									spt = sit->second;
								}
							}
							its.push_back(key);
							its.push_back(lst[o + 2]);
							its.push_back(lst[o]);
							its.push_back(lst[o + 1]);
							its.push_back(lst[o + 3]);
							its.push_back(spt);
						}
						auto fit = collect_fresh_.find(key);
						if (fresh_reads_all) {
							if (fit == collect_fresh_.end()) {
								collect_fresh_order_.push_back(key);
								FreshEntry fe;
								fe.main.t = t;
								fe.main.items = std::move(its);
								collect_fresh_.emplace(key, std::move(fe));
							} else {
								if (fit->second.main.t > t) {
									fit->second.more.push_back(std::move(fit->second.main));
									fit->second.main.t = t;
									fit->second.main.items = std::move(its);
								} else {
									FreshItemRun run;
									run.t = t;
									run.items = std::move(its);
									fit->second.more.push_back(std::move(run));
								}
							}
						} else if (fit == collect_fresh_.end() || fit->second.main.t <= t) {
							if (fit == collect_fresh_.end()) {
								collect_fresh_order_.push_back(key);
								FreshEntry fe;
								fe.main.t = t;
								fe.main.items = std::move(its);
								collect_fresh_.emplace(key, std::move(fe));
							} else {
								fit->second.main.t = t;
								fit->second.main.items = std::move(its);
							}
						}
					} else {
						if (!sp_map_.empty()) {
							for (int64_t j = 0; j < cnt; ++j) {
								const uint64_t uid = uint64_t(lst[i + 3 + size_t(j) * 4]);
								auto sit = sp_map_.find(uid);
								if (sit != sp_map_.end()) {
									sp_obs.push_back(int64_t(uid));
									sp_obs.push_back(sit->second);
								}
							}
						}
						collect_obs_.push_back(OBS_READ);
						collect_obs_.push_back(key);
						collect_obs_.push_back(t);
						collect_obs_.push_back(cnt);
						collect_obs_.insert(collect_obs_.end(), lst.begin() + int64_t(i + 3), lst.begin() + int64_t(end));
					}
				}
				i = end;
			}
		}
		if (m.has("gr") && wire_list(m["gr"], lst)) {
			size_t i = 0;
			while (i + 5 < lst.size()) {
				const int64_t t = lst[i + 1];
				const int64_t key = lst[i + 4];
				const int64_t cnt = lst[i + 5];
				if (!wirecount::fits(cnt, int64_t(i + 6), int64_t(lst.size()), 4)) {
					break;
				}
				const size_t end = i + 6 + size_t(cnt) * 4;
				if (rt->has_v2(key) && snap_keys.count(key) == 0) {
					if (!sp_map_.empty()) {
						for (int64_t j = 0; j < cnt; ++j) {
							const uint64_t uid = uint64_t(lst[i + 6 + size_t(j) * 4]);
							auto sit = sp_map_.find(uid);
							if (sit != sp_map_.end()) {
								sp_obs.push_back(int64_t(uid));
								sp_obs.push_back(sit->second);
							}
						}
					}
					collect_obs_.push_back(OBS_READ);
					collect_obs_.push_back(key);
					collect_obs_.push_back(t);
					collect_obs_.push_back(cnt);
					collect_obs_.insert(collect_obs_.end(), lst.begin() + int64_t(i + 6), lst.begin() + int64_t(end));
				}
				i = end;
			}
		}
		if (m.has("ew") && wire_list(m["ew"], lst)) {
			for (size_t i = 0; i + 4 <= lst.size(); i += 4) {
				const int64_t key = lst[i];
				if (rt->has_v2(key) && snap_keys.count(key) == 0) {
					collect_obs_.push_back(OBS_WALL);
					collect_obs_.push_back(key);
					collect_obs_.push_back(lst[i + 1]);
					collect_obs_.push_back(lst[i + 2]);
					collect_obs_.push_back(lst[i + 3]);
				}
			}
		}
		if (hints_on && rt->jside_count() > 0) {
			if (m.has("sx") && wire_list(m["sx"], lst)) {
				for (size_t i = 0; i + 7 <= lst.size(); i += 7) {
					const int64_t sk = lst[i] * 2 + lst[i + 1];
					if (!rt->has_jside(sk)) {
						continue;
					}
					if (lst[i + 3] == -1) {
						collect_obs_.push_back(OBS_ROW);
						collect_obs_.push_back(sk);
						collect_obs_.push_back(lst[i + 2]);
						collect_obs_.push_back(lst[i + 4]);
						collect_obs_.push_back(lst[i + 5]);
						collect_obs_.push_back(lst[i + 6]);
					} else {
						collect_obs_.push_back(OBS_HINT);
						collect_obs_.push_back(sk);
						collect_obs_.push_back(lst[i + 2]);
						collect_obs_.push_back(lst[i + 3]);
						collect_obs_.push_back(lst[i + 4]);
						collect_obs_.push_back(lst[i + 5]);
						collect_obs_.push_back(lst[i + 6]);
					}
				}
			}
			if (m.has("sh") && wire_list(m["sh"], lst)) {
				for (size_t i = 0; i + 2 <= lst.size(); i += 2) {
					const int64_t hk = lst[i];
					if (hk <= 0) {
						continue;
					}
					const int64_t hl = (hk - 1) % 8 + 1;
					const int64_t unit = (hk - 1) / 8;
					const int64_t side = rt->lane_splitter(unit) ? 0 : (hl - 1) % 2;
					if (rt->has_v2(hk) && hl >= 1 && hl <= 4 && rt->has_jside(unit * 2 + side)) {
						collect_obs_.push_back(OBS_HELD);
						collect_obs_.push_back(hk);
						collect_obs_.push_back(lst[i + 1]);
					}
				}
			}
		}
		if (m.has("pc") && wire_list(m["pc"], lst)) {
			std::unordered_map<int64_t, std::deque<std::pair<int64_t, int64_t>>> ids;
			if (m.has("pu") && wire_list(m["pu"], pu_lst)) {
				for (size_t i = 0; i + 3 <= pu_lst.size(); i += 3) {
					ids[pu_lst[i]].push_back({ pu_lst[i + 1], pu_lst[i + 2] });
				}
			}
			std::unordered_map<int64_t, int32_t> pc_total, pc_packed;
			for (size_t i = 0; i + 5 <= lst.size(); i += 5) {
				const int64_t key = lst[i];
				if (rt->has_v2(key) && snap_keys.count(key) == 0) {
					pc_total[key]++;
					if (lst[i + 2] >= 2 && (lst[i + 4] - lst[i + 3]) == (lst[i + 2] - 1) * lines_v2::GAP) {
						pc_packed[key]++;
					}
				}
			}
			struct PfEntry {
				int64_t tick, total, mid_pos, hash;
			};
			std::unordered_map<int64_t, std::vector<PfEntry>> pf_map;
			if (m.has("pf") && wire_list(m["pf"], pu_lst)) {
				for (size_t i = 0; i + 5 <= pu_lst.size(); i += 5) {
					pf_map[pu_lst[i]].push_back({ pu_lst[i + 1], pu_lst[i + 2], pu_lst[i + 3], pu_lst[i + 4] });
				}
			}
			for (size_t i = 0; i + 5 <= lst.size(); i += 5) {
				const int64_t key = lst[i];
				if (rt->has_v2(key) && snap_keys.count(key) == 0) {
					const auto pu_pair = pop_pu_for_pc(ids, key, lst[i + 2], lst[i + 3], lst[i + 4],
							pc_total, pc_packed, wst.pc_escalate);
					const PfEntry *matched_pf = nullptr;
					auto pit = pf_map.find(key);
					if (pit != pf_map.end()) {
						for (const PfEntry &pe : pit->second) {
							if (pe.tick == lst[i + 1]) {
								matched_pf = &pe;
								break;
							}
						}
					}
					collect_obs_.push_back(matched_pf ? OBS_CHECK_EX : OBS_CHECK);
					collect_obs_.push_back(key);
					collect_obs_.push_back(lst[i + 1]);
					collect_obs_.push_back(lst[i + 2]);
					collect_obs_.push_back(lst[i + 3]);
					collect_obs_.push_back(lst[i + 4]);
					collect_obs_.push_back(pu_pair.first);
					collect_obs_.push_back(pu_pair.second);
					if (matched_pf) {
						collect_obs_.push_back(matched_pf->total);
						collect_obs_.push_back(matched_pf->mid_pos);
						collect_obs_.push_back(matched_pf->hash);
					}
				}
			}
		}
		if (m.has("gh") && wire_list(m["gh"], lst)) {
			append_gh_obs(lst, rt, &snap_keys, collect_obs_);
		}
	}
	if (!sp_obs.empty()) {
		std::vector<int64_t> prefix;
		prefix.reserve(3 + sp_obs.size() + collect_obs_.size());
		prefix.push_back(OBS_SPOIL);
		prefix.push_back(int64_t(sp_obs.size() / 2));
		prefix.push_back(0);
		prefix.insert(prefix.end(), sp_obs.begin(), sp_obs.end());
		prefix.insert(prefix.end(), collect_obs_.begin(), collect_obs_.end());
		collect_obs_.swap(prefix);
	}
	return unread_snap_hit;
}

PackedInt64Array BeltLinesNative::observe_collected(int64_t until, bool counted) {
	sync();
	if (eng.lines.empty() && collect_obs_.empty()) {
		if (eng.tick() < until) {
			eng.step_to(until);
			done_tick_.store(eng.tick(), std::memory_order_release);
		}
		return PackedInt64Array();
	}
	std::vector<int64_t> out;
	Wire::observe(eng, collect_obs_.data(), int64_t(collect_obs_.size()), until, out, wst);
	eng.check_invariants_if_enabled();
	refresh_split_diag_snap();
	record_hrun_outcomes(out);
	done_tick_.store(eng.tick(), std::memory_order_release);
	if (hash_log_) {
		uint64_t h = 1469598103934665603ULL;
		for (int64_t v : out) {
			h = (h ^ uint64_t(v)) * 1099511628211ULL;
		}
		hash_note('o', until, h, eng.canon_hash());
	}
	if (!counted) {
		return vec_to_packed(out);
	}
	int64_t tally[13] = {};
	std::vector<int64_t> diff;
	tally_obs_vec(out, tally, diff);
	PackedInt64Array r;
	r.resize(int64_t(14 + diff.size()));
	int64_t *dst = r.ptrw();
	std::memcpy(dst, tally, sizeof(tally));
	dst[13] = eng.ledger_ok() ? 0 : 1;
	if (!diff.empty()) {
		std::memcpy(dst + 14, diff.data(), diff.size() * sizeof(int64_t));
	}
	return r;
}

void BeltLinesNative::prepare_demote(Object *router_obj, int64_t k) {
	sync();
	demote_lm_.clear();
	demote_sl_.clear();
	demote_qu_uids_.clear();
	demote_qu_vals_.clear();
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	if (rt == nullptr) {
		return;
	}
	const int64_t t = std::min(eng.tick(), k);
	std::vector<int64_t> its;
	for (int64_t key : rt->demoted_vec()) {
		if (key == LrOrderedSet::TOMB) {
			continue;
		}
		const BeltLaneRouterNative::Rec *rec = rt->lane_rec_ptr(key);
		if (rec == nullptr) {
			continue;
		}
		if (!rt->has_changed(key)) {
			demote_lm_.insert(demote_lm_.end(), rec->begin(), rec->end());
		}
		if (collect_has_sl_.count(key) > 0) {
			continue;
		}
		its.clear();
		Wire::piece_items(eng, key, its);
		demote_sl_.push_back(key);
		demote_sl_.push_back(t);
		demote_sl_.push_back(int64_t(its.size() / 4));
		for (size_t j = 0; j + 3 < its.size(); j += 4) {
			demote_sl_.push_back(its[j]);
			demote_sl_.push_back(its[j + 1]);
			demote_sl_.push_back(its[j + 3]);
			demote_sl_.push_back(its[j + 2]);
			auto qit = qu_map_.find(its[j]);
			if (qit != qu_map_.end()) {
				demote_qu_uids_.push_back(its[j]);
				demote_qu_vals_.push_back(qit->second);
			}
		}
	}
}

Array BeltLinesNative::prep_fresh_exec(BeltLaneRouterNative *rt, int64_t k, bool snap_tick, int load_reask,
		const int64_t *only_keys, size_t only_n, bool has_only, std::vector<int64_t> &reask_pairs,
		std::unordered_set<int64_t> *def_keys) {
	int64_t tick = std::max(eng.tick(), k);
	if (snap_tick && (!eng.lines.empty() || !collect_fresh_.empty())) {
		const int64_t et = eng.tick();
		int64_t oldest = k;
		for (int64_t key : collect_fresh_order_) {
			const auto it = collect_fresh_.find(key);
			if (it != collect_fresh_.end()) {
				oldest = std::min(oldest, it->second.main.t);
			}
		}
		if (!eng.lines.empty() && oldest < et) {
			oldest = std::max(oldest, et - int64_t(eng.held()));
			if (oldest < et) {
				eng.rewind(int32_t(et - oldest));
			}
		}
		tick = !eng.lines.empty() ? std::max(oldest, eng.tick()) : oldest;
	}
	std::vector<int64_t> items, keys, later;
	auto append_later = [&](int64_t key, int64_t mt, const std::vector<int64_t> &mits) {
		std::vector<int64_t> sps;
		for (size_t q = 0; q + 5 < mits.size(); q += 6) {
			if (mits[q + 5] > 0) {
				sps.push_back(mits[q + 2]);
				sps.push_back(mits[q + 5]);
			}
		}
		if (!sps.empty()) {
			later.push_back(OBS_SPOIL);
			later.push_back(int64_t(sps.size() / 2));
			later.push_back(0);
			later.insert(later.end(), sps.begin(), sps.end());
		}
		later.push_back(OBS_READ);
		later.push_back(key);
		later.push_back(mt);
		later.push_back(int64_t(mits.size() / 6));
		for (size_t q = 0; q + 5 < mits.size(); q += 6) {
			later.push_back(mits[q + 2]);
			later.push_back(mits[q + 3]);
			later.push_back(mits[q + 1]);
			later.push_back(mits[q + 4]);
		}
	};
	for (int64_t key : collect_fresh_order_) {
		if (!rt->has_v2(key)) {
			continue;
		}
		const FreshEntry &fe = collect_fresh_.at(key);
		keys.push_back(key);
		if (!snap_tick || fe.main.t <= tick) {
			items.insert(items.end(), fe.main.items.begin(), fe.main.items.end());
		} else {
			if (def_keys != nullptr) {
				def_keys->insert(key);
			}
			append_later(key, fe.main.t, fe.main.items);
		}
		if (load_reask > 0) {
			reask_pairs.push_back(key);
			reask_pairs.push_back(fe.main.t + load_reask);
		}
		for (const FreshItemRun &mr : fe.more) {
			append_later(key, mr.t, mr.items);
		}
		rt->clear_unread(key);
	}
	if (has_only) {
		for (size_t i = 0; i < only_n; ++i) {
			const int64_t key = only_keys[i];
			if (rt->has_v2(key) && collect_fresh_.count(key) == 0 && eng.line_of_piece(key) < 0) {
				rt->mark_unread(key);
			}
		}
	} else {
		for (int64_t key : rt->v2_vec()) {
			if (key != LrOrderedSet::TOMB && collect_fresh_.count(key) == 0 && eng.line_of_piece(key) < 0) {
				rt->mark_unread(key);
			}
		}
	}
	Array out;
	out.push_back(tick);
	out.push_back(vec_to_packed(items));
	out.push_back(vec_to_packed(keys));
	out.push_back(vec_to_packed(later));
	return out;
}

Array BeltLinesNative::run_v2_sync(Object *router_obj, int64_t k, bool jn, bool outprio_observed, bool snap_tick,
		int patch_mode, int load_reask, int64_t debug_key) {
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	Array out;
	if (rt == nullptr) {
		return out;
	}
	sync();
	const bool do_patch = (patch_mode > 0 && rt->pc_ok() && !eng.lines.empty());
	std::vector<int64_t> reask_pairs;
	int64_t patch_miss = 0, joins = 0, jsides = 0, jd_skip = 0, did = 0, res_lines = 0;
	PackedInt64Array pkeys_ret;
	if (do_patch) {
		const Array bp = rt->build_patch_pieces(jn, patch_mode, true);
		const PackedInt64Array chg = bp[0];
		pkeys_ret = bp[1];
		const PackedInt64Array removed = bp[2];
		const bool jd = bp[3];
		patch_miss = bp[4];
		if (jd || patch_mode == 2) {
			const Array jr = rt->build_junctions(jn, outprio_observed);
			const PackedInt64Array jflat = jr[0];
			jsides = jr[1];
			joins = jr[2];
			const bool jchanged = jr[3];
			if (!jd && jchanged) {
				++patch_miss;
			}
			set_junctions_now(jflat.ptr(), jflat.size());
		} else {
			jd_skip = 1;
			joins = -1;
			jsides = -1;
		}
		if (cap_id_ != 0) {
			BeltLinesDrawNative *d = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
			if (d) {
				d->capture_from(this);
			}
		}
		std::unordered_set<int64_t> def_keys;
		const Array prep = prep_fresh_exec(rt, k, snap_tick, load_reask, pkeys_ret.ptr(), size_t(pkeys_ret.size()), true, reask_pairs,
				&def_keys);
		const int64_t tick = prep[0];
		const PackedInt64Array items = prep[1];
		const PackedInt64Array fkeys = prep[2];
		const PackedInt64Array later = prep[3];
		std::vector<int64_t> fp(fkeys.ptr(), fkeys.ptr() + fkeys.size());
		std::vector<int64_t> rm(removed.ptr(), removed.ptr() + removed.size());
		const int r = Wire::patch_keep(eng, pieces_of(chg, rt), rm, snap_of(items, 6), fp, tick, &wst, &def_keys);
		done_tick_.store(eng.tick(), std::memory_order_release);
		if (cap_id_ != 0) {
			BeltLinesDrawNative *d = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
			if (d) {
				d->sync_geo();
			}
		}
		if (!later.is_empty()) {
			std::vector<int64_t> r2;
			Wire::observe(eng, later.ptr(), later.size(), k, r2, wst);
			done_tick_.store(eng.tick(), std::memory_order_release);
		} else if (eng.tick() < k) {
			eng.step_to(k);
			done_tick_.store(eng.tick(), std::memory_order_release);
		}
		did = (r != 0) ? 2 : 1;
		res_lines = line_count();
	} else {
		const PackedInt64Array pieces = rt->build_rebuild_pieces(jn);
		const Array jr = rt->build_junctions(jn, outprio_observed);
		const PackedInt64Array jflat = jr[0];
		jsides = jr[1];
		joins = jr[2];
		set_junctions_now(jflat.ptr(), jflat.size());
		std::unordered_set<int64_t> def_keys;
		const Array prep = prep_fresh_exec(rt, k, snap_tick, load_reask, nullptr, 0, false, reask_pairs, &def_keys);
		const int64_t tick = prep[0];
		const PackedInt64Array items = prep[1];
		const PackedInt64Array fkeys = prep[2];
		const PackedInt64Array later = prep[3];
		if (debug_key >= 0) {
			UtilityFunctions::print(vformat("belt-v2 debug: rebuild k %d tick %d: fresh %d, unread %d, lanes %d",
					k, tick, int64_t(collect_fresh_.size()), rt->unread_count(), rt->v2_count()));
		}
		std::vector<int64_t> fp(fkeys.ptr(), fkeys.ptr() + fkeys.size());
		Wire::rebuild_keep(eng, pieces_of(pieces, rt), snap_of(items, 6), fp, tick, &wst, &def_keys);
		done_tick_.store(eng.tick(), std::memory_order_release);
		if (!later.is_empty()) {
			std::vector<int64_t> r2;
			Wire::observe(eng, later.ptr(), later.size(), k, r2, wst);
			done_tick_.store(eng.tick(), std::memory_order_release);
		} else if (eng.tick() < k) {
			eng.step_to(k);
			done_tick_.store(eng.tick(), std::memory_order_release);
		}
		did = 0;
		res_lines = int64_t(eng.lines.size());
	}
	out.push_back(did);
	out.push_back(res_lines);
	out.push_back(pkeys_ret);
	out.push_back(patch_miss);
	out.push_back(joins);
	out.push_back(jsides);
	out.push_back(jd_skip);
	out.push_back(eng.ledger_ok() ? 1 : 0);
	out.push_back(vec_to_packed(reask_pairs));
	return out;
}

Array BeltLinesNative::run_patch_async(Object *router_obj, int64_t k, bool jn, bool outprio_observed, bool snap_tick,
		int load_reask) {
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	Array out;
	if (rt == nullptr) {
		return out;
	}
	const Array bp = rt->build_patch_pieces(jn, 1, true);
	const PackedInt64Array chg = bp[0];
	const PackedInt64Array keys = bp[1];
	const PackedInt64Array removed = bp[2];
	const bool jd = bp[3];
	int64_t jsides = -1, joins = -1;
	PackedInt64Array jflat;
	bool jhas = false;
	if (jd) {
		const Array jr = rt->build_junctions(jn, outprio_observed);
		jflat = jr[0];
		jsides = jr[1];
		joins = jr[2];
		jhas = true;
	}
	std::vector<int64_t> ff, more, cand, reask_pairs;
	for (int64_t key : collect_fresh_order_) {
		if (!rt->has_v2(key)) {
			continue;
		}
		const FreshEntry &fe = collect_fresh_.at(key);
		ff.push_back(key);
		ff.push_back(fe.main.t);
		ff.push_back(int64_t(fe.main.items.size() / 6));
		ff.insert(ff.end(), fe.main.items.begin(), fe.main.items.end());
		if (load_reask > 0) {
			reask_pairs.push_back(key);
			reask_pairs.push_back(fe.main.t + load_reask);
		}
		for (const FreshItemRun &mr : fe.more) {
			more.push_back(key);
			more.push_back(mr.t);
			more.push_back(int64_t(mr.items.size() / 6));
			more.insert(more.end(), mr.items.begin(), mr.items.end());
		}
		rt->clear_unread(key);
	}
	for (int64_t i = 0; i < keys.size(); ++i) {
		const int64_t key = keys[i];
		if (rt->has_v2(key) && collect_fresh_.count(key) == 0) {
			cand.push_back(key);
		}
	}
	Job j;
	j.until = k;
	j.sync = true;
	j.s_obs.swap(collect_obs_);
	j.s_chg.assign(chg.ptr(), chg.ptr() + chg.size());
	j.s_chg_stop.reserve(size_t(chg.size() / 6));
	for (int64_t i = 0; i + 5 < chg.size(); i += 6) {
		j.s_chg_stop.push_back(rt->unit_stopped((chg[i] - 1) / 8) ? 1 : 0);
	}
	j.s_fresh_stride = 6;
	j.s_rm.assign(removed.ptr(), removed.ptr() + removed.size());
	j.s_fresh = std::move(ff);
	j.s_more = std::move(more);
	j.s_cand = std::move(cand);
	j.s_junc.assign(jflat.ptr(), jflat.ptr() + jflat.size());
	j.s_has_junc = jhas;
	j.s_snap = snap_tick;
	if (cap_id_ != 0) {
		j.cap = Object::cast_to<BeltLinesDrawNative>(ObjectDB::get_instance(cap_id_));
	}
	{
		std::lock_guard<std::mutex> lk(q_mx_);
		if (!worker_.joinable()) {
			worker_ = std::thread([this] { worker_loop(); });
			sampler_start();
		}
		async_used_ = true;
		if (pending_ == 0) {
			done_tick_.store(eng.tick(), std::memory_order_release);
		}
		pending_++;
		last_until_ = k;
		j.sched.swap(pre_sched_);
		pre_sched_.clear();
		pre_ef_count_ = 0;
		j.spots.swap(pre_spots_);
		pre_spots_.clear();
		j.has_spots = pre_has_spots_;
		pre_has_spots_ = false;
		jobs_.push_back(std::move(j));
		sync_status_locked();
	}
	q_cv_.notify_all();
	out.push_back(keys);
	out.push_back(joins);
	out.push_back(jsides);
	out.push_back(jd ? 0 : 1);
	out.push_back(vec_to_packed(reask_pairs));
	return out;
}

PackedInt64Array BeltLinesNative::take_sync_results_into(Object *router_obj) {
	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	const PackedInt64Array r = take_sync_results();
	int64_t fallbacks = 0, lines_cnt = -1;
	int64_t i = 0;
	while (i + 2 < r.size()) {
		if (r[i] != 0) {
			++fallbacks;
		}
		lines_cnt = r[i + 1];
		const int64_t n = r[i + 2];
		if (rt != nullptr && n > 0) {
			for (int64_t q = 0; q < n && i + 3 + q < r.size(); ++q) {
				const int64_t key = r[i + 3 + q];
				if (rt->has_v2(key)) {
					rt->mark_unread(key);
				}
			}
		}
		if (n < 0) {
			break;
		}
		i += 3 + n;
	}
	PackedInt64Array out;
	out.resize(2);
	out.set(0, fallbacks);
	out.set(1, lines_cnt);
	return out;
}

int64_t BeltLinesNative::spot_of(int64_t id, const SrcRec &r, bool drill_spot_learn) const {
	if (drill_spot_learn) {
		auto it = src_spot_.find(id);
		if (it != src_spot_.end()) {
			return it->second;
		}
	}
	return r.f[1];
}

void BeltLinesNative::learn_spot(int64_t id, int64_t pos) {
	auto &seen = src_seen_[id];
	seen.push_back(pos);
	constexpr size_t SPOT_KEPT = 16;
	if (seen.size() > SPOT_KEPT) {
		seen.erase(seen.begin(), seen.begin() + int64_t(seen.size() - SPOT_KEPT));
	}
	std::unordered_map<int64_t, int> counts;
	int64_t least = int64_t(1) << 30;
	int64_t least2 = int64_t(1) << 30;
	for (int64_t p : seen) {
		const int c = ++counts[p];
		least = std::min(least, p);
		if (c >= 2) {
			least2 = std::min(least2, p);
		}
	}
	const int64_t spot = (least2 < (int64_t(1) << 30)) ? least2 : least;
	auto sit = src_spot_.find(id);
	if (sit == src_spot_.end() || sit->second != spot) {
		src_spot_[id] = spot;
		spots_dirty_ = true;
	}
}

PackedInt64Array BeltLinesNative::sched_parts(const Array &parts, int64_t k, Object *router_obj, bool sched_async_on,
		bool put_backdate, bool drill_unread_only, bool drill_fix_place, bool drill_spot_learn, bool sched_log_on) {
	constexpr int64_t SRC_KIND_DRILL = 1;
	constexpr int64_t SRC_KIND_BONUS = 6;
	constexpr int64_t SCHED_SCALE = 16777216;
	constexpr size_t SRC_PUTS_KEPT = 4;
	constexpr int64_t PROV = 2251799813685248LL;
	constexpr int64_t PROV_DRILL = 1125899906842624LL;

	BeltLaneRouterNative *rt = Object::cast_to<BeltLaneRouterNative>(router_obj);
	std::vector<int64_t> lst;
	for (int64_t pi = 0; pi < parts.size(); ++pi) {
		const Dictionary m = parts[pi];
		if (m.has("ss") && wire_list(m["ss"], lst)) {
			for (size_t i = 0; i + 11 <= lst.size(); i += 11) {
				const int64_t id = lst[i];
				const int64_t kind = lst[i + 1];
				if (kind != SRC_KIND_DRILL && kind != SRC_KIND_BONUS) {
					continue;
				}
				if (lst[i + 10] == 4) {
					spots_dirty_ = true;
					if (src_.erase(id) > 0) {
						src_order_.erase(std::remove(src_order_.begin(), src_order_.end(), id), src_order_.end());
					}
					src_put_.erase(id);
					src_last_.erase(id);
					src_seen_.erase(id);
					src_spot_.erase(id);
					continue;
				}
				auto oit = src_.find(id);
				int64_t ann = 0;
				if (oit != src_.end()) {
					ann = oit->second.f[8];
					if (oit->second.f[0] != lst[i + 2]) {
						src_seen_.erase(id);
						src_spot_.erase(id);
					}
				} else {
					src_order_.push_back(id);
				}
				spots_dirty_ = true;
				SrcRec rec;
				rec.f[0] = lst[i + 2];
				rec.f[1] = lst[i + 3];
				rec.f[2] = lst[i + 4];
				rec.f[3] = lst[i + 5];
				rec.f[4] = lst[i + 6];
				rec.f[5] = lst[i + 7];
				rec.f[6] = lst[i + 8];
				rec.f[7] = lst[i + 10];
				rec.f[8] = ann;
				src_[id] = rec;
			}
		}
	}
	const bool no_wait = sched_async_on && async_used_;
	std::vector<int64_t> sp;
	bool has_sp = false;
	if (spots_dirty_ && put_backdate) {
		spots_dirty_ = false;
		has_sp = true;
		for (int64_t id : src_order_) {
			const SrcRec &r = src_.at(id);
			sp.push_back(r.f[0]);
			sp.push_back(spot_of(id, r, drill_spot_learn));
		}
		if (!no_wait) {
			sync();
			put_spots_now(sp.data(), int64_t(sp.size()));
		}
	}
	int64_t et = 0, tick_us = 0, planned = 0, named = 0, missed = 0, unplanned = 0, dropped = 0;
	if (!no_wait && src_.empty()) {
		PackedInt64Array res;
		res.resize(6);
		return res;
	}
	if (no_wait) {
		et = tick_queued();
	} else {
		const auto tt0 = std::chrono::steady_clock::now();
		et = tick();
		tick_us = int64_t(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - tt0).count());
	}
	std::vector<int64_t> ev;
	if (!src_.empty() && rt != nullptr) {
		for (int64_t id : src_order_) {
			SrcRec &rec = src_.at(id);
			const int64_t key = rec.f[0];
			if (rec.f[7] != 0 || rec.f[4] <= 0 || !rt->has_v2(key)) {
				continue;
			}
			if (drill_unread_only && rec.f[8] != 1) {
				continue;
			}
			auto lit = src_last_.find(id);
			const int64_t after = std::max(et, lit == src_last_.end() ? et : lit->second);
			int64_t nk = std::max<int64_t>(1, int64_t(std::floor(double(after - rec.f[6]) * double(rec.f[4]) / double(SCHED_SCALE))) - 1);
			int made = 0;
			for (int q = 0; q < 64; ++q) {
				const int64_t pt = rec.f[6] + int64_t(std::floor(double(nk * SCHED_SCALE - rec.f[5]) / double(rec.f[4]))) + 2;
				++nk;
				if (pt <= after) {
					continue;
				}
				if (pt > k) {
					break;
				}
				const int64_t our = PROV | PROV_DRILL | ((id & 0x3FFFFFLL) << 24) | (pt & 0xFFFFFFLL);
				const int64_t spot = spot_of(id, rec, drill_spot_learn);
				const int64_t row[8] = { 0, pt, key, spot, our, rec.f[2], rec.f[3], 0 };
				ev.insert(ev.end(), row, row + 8);
				if (sched_log_on) {
					Array entry;
					entry.push_back(0);
					entry.push_back(id);
					entry.push_back(pt);
					entry.push_back(key);
					entry.push_back(spot);
					entry.push_back(our);
					sched_log_.push_back(entry);
				}
				auto &puts = src_put_[id];
				puts.emplace_back(pt, our);
				if (puts.size() > SRC_PUTS_KEPT) {
					puts.erase(puts.begin(), puts.begin() + int64_t(puts.size() - SRC_PUTS_KEPT));
				}
				src_last_[id] = pt;
				++planned;
				++made;
				if (drill_unread_only && made >= 1) {
					rec.f[8] = 0;
					break;
				}
			}
		}
		for (int64_t pi = 0; pi < parts.size(); ++pi) {
			const Dictionary m = parts[pi];
			if (m.has("sv") && wire_list(m["sv"], lst)) {
				for (size_t i = 0; i + 12 <= lst.size(); i += 12) {
					const int64_t id = lst[i];
					auto sit = src_.find(id);
					if (sit == src_.end()) {
						continue;
					}
					SrcRec &rec = sit->second;
					const int64_t t = lst[i + 2];
					const int64_t flags = lst[i + 3];
					const int64_t guid = lst[i + 6];
					const int64_t gpos = lst[i + 7];
					const int64_t key = rec.f[0];
					auto &puts = src_put_[id];
					int mine = -1;
					for (int q = int(puts.size()) - 1; q >= 0; --q) {
						if (puts[size_t(q)].first <= t) {
							mine = q;
							break;
						}
					}
					if (sched_log_on) {
						Array entry;
						entry.push_back(1);
						entry.push_back(id);
						entry.push_back(t);
						entry.push_back(guid);
						entry.push_back(gpos);
						entry.push_back(flags);
						entry.push_back(mine >= 0 ? puts[size_t(mine)].second : int64_t(0));
						sched_log_.push_back(entry);
					}
					if (rt->has_v2(key)) {
						if (mine >= 0) {
							const int64_t our = puts[size_t(mine)].second;
							if (guid > 0 && (flags & 3) == 1 && gpos >= 0 && drill_fix_place) {
								const int64_t row[8] = { 3, t, key, gpos, our, rec.f[2], rec.f[3], guid };
								ev.insert(ev.end(), row, row + 8);
								++named;
							} else if (guid > 0 && (flags & 3) != 0) {
								const int64_t row[8] = { 1, t, key, 0, our, 0, 0, guid };
								ev.insert(ev.end(), row, row + 8);
								++named;
							} else if ((flags & 3) == 0) {
								const int64_t row[8] = { 2, t, key, 0, our, 0, 0, 0 };
								ev.insert(ev.end(), row, row + 8);
								++missed;
							}
							puts.erase(puts.begin(), puts.begin() + mine + 1);
						} else if (guid > 0 && (flags & 3) != 0 && gpos >= 0 && rec.f[8] == 1) {
							const int64_t row[8] = { 0, t, key, gpos, guid, rec.f[2], rec.f[3], 0 };
							ev.insert(ev.end(), row, row + 8);
							++unplanned;
						}
					}
					if (drill_spot_learn && guid > 0 && (flags & 3) == 1 && gpos >= 0) {
						learn_spot(id, gpos);
					}
					rec.f[7] = lst[i + 8];
					rec.f[5] = lst[i + 9];
					rec.f[6] = lst[i + 10];
					rec.f[4] = lst[i + 11];
					rec.f[8] = (flags & 4) != 0 ? 1 : 0;
				}
			}
		}
	}
	if (no_wait) {
		if (has_sp || !ev.empty()) {
			schedule_async_raw(ev, sp, has_sp, false);
		}
	} else if (!ev.empty()) {
		sync();
		dropped = schedule_now(ev.data(), int64_t(ev.size()));
		done_tick_.store(eng.tick(), std::memory_order_release);
	}
	PackedInt64Array res;
	res.resize(6);
	res.set(0, planned);
	res.set(1, named);
	res.set(2, missed);
	res.set(3, unplanned);
	res.set(4, dropped);
	res.set(5, tick_us);
	return res;
}

Dictionary BeltLinesNative::sched_spots_snapshot() const {
	Dictionary d;
	for (const auto &kv : src_spot_) {
		d[kv.first] = kv.second;
	}
	return d;
}

Array BeltLinesNative::take_sched_log() {
	Array out = sched_log_;
	sched_log_ = Array();
	return out;
}

// ---------------------------------------------------------------------------------- HSW batch (--belt-verify-hand)

namespace {

inline double seg_project_d2(double hx, double hy, double ax, double ay, double bx, double by,
		double &out_t, double &out_qx, double &out_qy) {
	const double dx = bx - ax;
	const double dy = by - ay;
	const double ll = dx * dx + dy * dy;
	double t = 0.0;
	if (ll > 0.0) {
		t = std::min(std::max(((hx - ax) * dx + (hy - ay) * dy) / ll, 0.0), 1.0);
	}
	out_t = t;
	out_qx = ax + dx * t;
	out_qy = ay + dy * t;
	const double qx = out_qx - hx;
	const double qy = out_qy - hy;
	return qx * qx + qy * qy;
}

inline void lane_project(const BeltLaneRouterNative::Rec &r, double hx, double hy,
		double &out_d2, double &out_pos, double &out_qx, double &out_qy) {
	const double half = double(r[2]) * 0.5;
	out_d2 = std::numeric_limits<double>::infinity();
	out_pos = 0.0;
	out_qx = double(r[4]);
	out_qy = double(r[5]);
	for (int s = 0; s < 2; ++s) {
		const double ax = double(s == 0 ? r[4] : r[6]);
		const double ay = double(s == 0 ? r[5] : r[7]);
		const double bx = double(s == 0 ? r[6] : r[8]);
		const double by = double(s == 0 ? r[7] : r[9]);
		double t = 0.0, qx = 0.0, qy = 0.0;
		const double d2 = seg_project_d2(hx, hy, ax, ay, bx, by, t, qx, qy);
		if (d2 < out_d2) {
			out_d2 = d2;
			out_pos = half * (double(s) + t);
			out_qx = qx;
			out_qy = qy;
		}
	}
}

} // namespace

void BeltLinesNative::set_inserter(int64_t unit, int64_t px, int64_t py, int64_t dx, int64_t dy, int64_t belt_stack) {
	if (unit <= 0) {
		return;
	}
	hsw_ins_[unit] = HswIns{ px, py, dx, dy, std::max<int64_t>(belt_stack, 1), done_tick_.load(std::memory_order_acquire) };
}

void BeltLinesNative::set_inserter_stack(int64_t unit, int64_t belt_stack) {
	if (unit <= 0) {
		return;
	}
	if (belt_stack <= 1) {
		hsw_ins_stack_.erase(unit);
	} else {
		hsw_ins_stack_[unit] = belt_stack;
	}
}

void BeltLinesNative::drop_inserter(int64_t unit) {
	hsw_ins_.erase(unit);
	hsw_ins_stack_.erase(unit);
	hsw_swings_.erase(unit);
	hsw_ie_live_.erase(unit);
}

void BeltLinesNative::note_ie_hsw(int64_t unit, int64_t tick, bool gone) {
	if (unit <= 0) {
		return;
	}
	if (gone) {
		hsw_ie_live_.erase(unit);
		return;
	}
	auto it = hsw_ie_live_.find(unit);
	if (it == hsw_ie_live_.end() || tick > it->second) {
		hsw_ie_live_[unit] = tick;
	}
	if (hsw_ie_live_.size() > 8192) {
		for (auto pit = hsw_ie_live_.begin(); pit != hsw_ie_live_.end();) {
			if (tick - pit->second > 1200) {
				pit = hsw_ie_live_.erase(pit);
			} else {
				++pit;
			}
		}
		if (hsw_ie_live_.size() > 8192) {
			for (auto pit = hsw_ie_live_.begin(); pit != hsw_ie_live_.end() && hsw_ie_live_.size() > 4096;) {
				if (pit->first != unit) {
					pit = hsw_ie_live_.erase(pit);
				} else {
					++pit;
				}
			}
		}
	}
}

void BeltLinesNative::hsw_prune(int64_t prune_tick) {
	if (hsw_swings_.size() > 1024) {
		for (auto it = hsw_swings_.begin(); it != hsw_swings_.end();) {
			const int64_t last_t = std::max(it->second.land_tick, it->second.start_tick);
			if (prune_tick - last_t > 600) {
				it = hsw_swings_.erase(it);
			} else {
				++it;
			}
		}
		if (hsw_swings_.size() > 4096) {
			std::vector<std::pair<uint64_t, int64_t>> order;
			order.reserve(hsw_swings_.size());
			for (const auto &kv : hsw_swings_) {
				order.push_back({ kv.second.seq, kv.first });
			}
			const size_t drop_n = order.size() - 4096;
			std::nth_element(order.begin(), order.begin() + int64_t(drop_n), order.end());
			for (size_t i = 0; i < drop_n; ++i) {
				hsw_swings_.erase(order[i].second);
			}
		}
	}
	if (hsw_ie_live_.size() > 2048) {
		for (auto it = hsw_ie_live_.begin(); it != hsw_ie_live_.end();) {
			if (prune_tick - it->second > 1200) {
				it = hsw_ie_live_.erase(it);
			} else {
				++it;
			}
		}
		if (hsw_ie_live_.size() > 8192) {
			std::vector<std::pair<int64_t, int64_t>> order;
			order.reserve(hsw_ie_live_.size());
			for (const auto &kv : hsw_ie_live_) {
				order.push_back({ kv.second, kv.first });
			}
			const size_t drop_n = order.size() - 4096;
			std::nth_element(order.begin(), order.begin() + int64_t(drop_n), order.end());
			for (size_t i = 0; i < drop_n; ++i) {
				hsw_ie_live_.erase(order[i].second);
			}
		}
	}
	if (hsw_ins_.size() > 16384) {
		for (auto it = hsw_ins_.begin(); it != hsw_ins_.end();) {
			if (prune_tick - it->second.last_tick > 3600 &&
					hsw_swings_.count(it->first) == 0 && hsw_ie_live_.count(it->first) == 0) {
				it = hsw_ins_.erase(it);
			} else {
				++it;
			}
		}
		if (hsw_ins_.size() > 32768) {
			std::vector<std::pair<int64_t, int64_t>> order;
			order.reserve(hsw_ins_.size());
			for (const auto &kv : hsw_ins_) {
				order.push_back({ kv.second.last_tick, kv.first });
			}
			const size_t drop_n = order.size() - 16384;
			std::nth_element(order.begin(), order.begin() + int64_t(drop_n), order.end());
			for (size_t i = 0; i < drop_n; ++i) {
				hsw_ins_.erase(order[i].second);
			}
		}
	}
	if (hsw_ins_stack_.size() > 16384) {
		for (auto it = hsw_ins_stack_.begin(); it != hsw_ins_stack_.end();) {
			if (hsw_ins_.count(it->first) == 0 && hsw_swings_.count(it->first) == 0 && hsw_ie_live_.count(it->first) == 0) {
				it = hsw_ins_stack_.erase(it);
			} else {
				++it;
			}
		}
		for (auto it = hsw_ins_stack_.begin(); it != hsw_ins_stack_.end() && hsw_ins_stack_.size() > 32768;) {
			it = hsw_ins_stack_.erase(it);
		}
	}
}

Dictionary BeltLinesNative::hsw_stats() const {
	Dictionary d;
	d["hsw_swings"] = hsw_swings_n_;
	d["hsw_takes"] = hsw_takes_n_;
	d["hsw_puts"] = hsw_puts_n_;
	d["hsw_blocked"] = hsw_blocked_n_;
	d["hsw_landed"] = hsw_landed_n_;
	d["hsw_gone"] = hsw_gone_n_;
	d["hsw_revoked"] = hsw_revoked_n_;
	d["hsw_skipped"] = hsw_skipped_n_;
	return d;
}

void BeltLinesNative::set_hsw_take_side(bool on) {
	sync();
	hsw_take_side_ = on;
	eng.take_sure = on;
}

void BeltLinesNative::set_hsw_take_part(bool on) {
	sync();
	eng.take_part = on;
}

void BeltLinesNative::set_hsw_put_side(bool on) {
	sync();
	hsw_put_side_ = on;
}

// The two lanes of `belt` a hand reaches, as the game has them (measured: tools/belt_live/hand_lanes.py, docs/BELT-DETERMINISM.md
// "Which lane"): the near one's middle is the nearest to the inserter, at a tie (a straight belt towards or away from the hand)
// the lower line; the far one is its pair. The game takes off the near one while it has what the hand wants, and puts on the
// far one. On a splitter it takes off the outputs and puts on the inputs. Both -1 when either lane isn't known here.
void BeltLinesNative::hsw_hand_lanes(const BeltLaneRouterNative *rt, const HswIns &ins, int64_t belt, bool put,
		int64_t &near_key, int64_t &far_key) {
	near_key = -1;
	far_key = -1;
	const double hx = double(ins.px + ins.dx) * 0.5, hy = double(ins.py + ins.dy) * 0.5;
	double best = std::numeric_limits<double>::infinity();
	int near_ln = 0;
	for (int ln = 1; ln <= 8; ++ln) {
		const int64_t key = belt * 8 + ln;
		const BeltLaneRouterNative::Rec *r = rt->has_v2(key) ? rt->lane_rec_ptr(key) : nullptr;
		if (r == nullptr || (*r)[2] <= 0 || (*r)[1] == 4 || (*r)[1] == (put ? 6 : 5)) {
			continue;
		}
		const double d = std::hypot(double((*r)[6]) - hx, double((*r)[7]) - hy);
		if (d < best - 4.0) {
			best = d;
			near_ln = ln;
		}
	}
	if (near_ln == 0) {
		return;
	}
	const int64_t other = belt * 8 + (near_ln % 2 == 1 ? near_ln + 1 : near_ln - 1);
	if (!rt->has_v2(other) || rt->lane_rec_ptr(other) == nullptr) {
		return;
	}
	near_key = belt * 8 + near_ln;
	far_key = other;
}

bool BeltLinesNative::hsw_resolve_drop(const BeltLaneRouterNative *rt, int64_t unit, int64_t belt, int64_t line,
		int64_t place, int64_t &out_key, int64_t &out_pos) const {
	if (line > 0 && place >= 0) {
		const int64_t key = belt * 8 + line;
		if (rt != nullptr) {
			if (!rt->has_v2(key)) {
				return false;
			}
			const BeltLaneRouterNative::Rec *r = rt->lane_rec_ptr(key);
			const int64_t max_p = (r != nullptr && (*r)[2] > 0) ? ((*r)[2] - 1) : 255;
			out_key = key;
			out_pos = std::min<int64_t>(std::max<int64_t>(place, 0), max_p);
			return true;
		}
		const int32_t pi = eng.piece_index(key);
		if (pi < 0 || eng.pieces[size_t(pi)].line < 0) {
			return false;
		}
		const int64_t max_p = std::max<int64_t>(int64_t(eng.pieces[size_t(pi)].length) - 1, 0);
		out_key = key;
		out_pos = std::min<int64_t>(std::max<int64_t>(place, 0), max_p);
		return true;
	}
	auto ins_it = hsw_ins_.find(unit);
	if (hsw_put_side_ && rt != nullptr && ins_it != hsw_ins_.end()) {
		int64_t near_key = -1;
		hsw_hand_lanes(rt, ins_it->second, belt, true, near_key, out_key);
		if (out_key < 0) {
			return false;
		}
		const BeltLaneRouterNative::Rec &r = *rt->lane_rec_ptr(out_key);
		double d2 = 0.0, pos = 0.0, qx = 0.0, qy = 0.0;
		lane_project(r, double(ins_it->second.dx), double(ins_it->second.dy), d2, pos, qx, qy);
		if (std::abs((r[6] - r[4]) * (r[9] - r[7]) - (r[7] - r[5]) * (r[8] - r[6])) > 256) {
			pos = double(r[2]) * 0.5; // (a turn: onto its middle)
		}
		out_pos = std::min<int64_t>(std::max<int64_t>(int64_t(std::llround(pos)) - r[3], 0), std::max<int64_t>(r[2] - 1, 0));
		return true;
	}
	if (rt != nullptr && ins_it != hsw_ins_.end()) {
		const HswIns &ins = ins_it->second;
		struct Cand {
			int64_t key;
			double d;
			double pk_d2;
			int64_t p;
		};
		std::vector<Cand> cands;
		double min_d = std::numeric_limits<double>::infinity();
		for (int ln = 1; ln <= 8; ++ln) {
			const int64_t key = belt * 8 + ln;
			if (!rt->has_v2(key)) {
				continue;
			}
			const BeltLaneRouterNative::Rec *r = rt->lane_rec_ptr(key);
			if (r == nullptr || (*r)[1] == 4 || (*r)[2] <= 0) {
				continue;
			}
			double d2 = 0.0, pos = 0.0, qx = 0.0, qy = 0.0;
			lane_project(*r, double(ins.dx), double(ins.dy), d2, pos, qx, qy);
			const double d = std::sqrt(d2);
			const double pkx = qx - double(ins.px);
			const double pky = qy - double(ins.py);
			const double pk_d2 = pkx * pkx + pky * pky;
			const int64_t max_p = std::max<int64_t>((*r)[2] - 1, 0);
			const int64_t cand_p = std::min<int64_t>(std::max<int64_t>(int64_t(std::llround(pos)) - (*r)[3], 0), max_p);
			cands.push_back(Cand{ key, d, pk_d2, cand_p });
			if (d < min_d) {
				min_d = d;
			}
		}
		if (!cands.empty()) {
			const Cand *best = nullptr;
			for (const Cand &c : cands) {
				if (c.d - min_d >= 16.0) {
					continue;
				}
				if (best == nullptr || c.pk_d2 > best->pk_d2 + 1e-6 ||
						(std::abs(c.pk_d2 - best->pk_d2) <= 1e-6 && c.d < best->d)) {
					best = &c;
				}
			}
			if (best != nullptr) {
				out_key = best->key;
				out_pos = best->p;
				return true;
			}
		}
		return false;
	}
	// Fallback when geometry or router is omitted (unit tests passing line <= 0)
	if (line > 0) {
		const int64_t key = belt * 8 + line;
		const int32_t pi = eng.piece_index(key);
		if (pi >= 0 && eng.pieces[size_t(pi)].line >= 0) {
			const int64_t len = std::max<int64_t>(eng.pieces[size_t(pi)].length, 1);
			const int64_t step = eng.pieces[size_t(pi)].speed;
			out_key = key;
			out_pos = place >= 0 ? std::min<int64_t>(place, len - 1) : std::max<int64_t>(0, len / 2 - step);
			return true;
		}
	}
	for (int ln = 1; ln <= 8; ++ln) {
		const int64_t key = belt * 8 + ln;
		if (rt != nullptr ? rt->has_v2(key) : (eng.piece_index(key) >= 0)) {
			out_key = key;
			if (place >= 0) {
				out_pos = place;
			} else if (rt != nullptr && rt->lane_rec_ptr(key) != nullptr) {
				const BeltLaneRouterNative::Rec &r = *rt->lane_rec_ptr(key);
				out_pos = std::max<int64_t>(0, r[2] / 2 - r[3]);
			} else {
				const int32_t pi = eng.piece_index(key);
				out_pos = pi >= 0 ? std::max<int64_t>(0, int64_t(eng.pieces[size_t(pi)].length) / 2 - eng.pieces[size_t(pi)].speed) : 120;
			}
			return true;
		}
	}
	return false;
}

void BeltLinesNative::hsw_resolve_take(const BeltLaneRouterNative *rt, int64_t unit, int64_t belt, int64_t line,
		int64_t &out_k1, int64_t &out_k2) const {
	out_k1 = -1;
	out_k2 = -1;
	if (line > 0) {
		const int64_t key = belt * 8 + line;
		if (rt != nullptr ? rt->has_v2(key) : (eng.piece_index(key) >= 0)) {
			out_k1 = key;
		}
		return;
	}
	auto ins_it = hsw_ins_.find(unit);
	if (hsw_take_side_ && rt != nullptr && ins_it != hsw_ins_.end()) {
		hsw_hand_lanes(rt, ins_it->second, belt, false, out_k1, out_k2);
		return;
	}
	if (rt != nullptr && ins_it != hsw_ins_.end()) {
		const HswIns &ins = ins_it->second;
		struct LaneDist {
			double d2;
			int64_t key;
		};
		std::vector<LaneDist> best;
		for (int ln = 1; ln <= 8; ++ln) {
			const int64_t key = belt * 8 + ln;
			if (!rt->has_v2(key)) {
				continue;
			}
			const BeltLaneRouterNative::Rec *r = rt->lane_rec_ptr(key);
			if (r == nullptr || (*r)[1] == 4 || (*r)[2] <= 0) {
				continue;
			}
			double d2 = 0.0, pos = 0.0, qx = 0.0, qy = 0.0;
			lane_project(*r, double(ins.px), double(ins.py), d2, pos, qx, qy);
			best.push_back(LaneDist{ d2, key });
		}
		if (!best.empty()) {
			std::sort(best.begin(), best.end(), [](const LaneDist &a, const LaneDist &b) {
				return a.d2 < b.d2;
			});
			out_k1 = best[0].key;
			if (best.size() > 1) {
				out_k2 = best[1].key;
			}
		}
		return;
	}
	for (int ln = 1; ln <= 8; ++ln) {
		const int64_t key = belt * 8 + ln;
		const bool ok = (rt != nullptr) ? rt->has_v2(key) : (eng.piece_index(key) >= 0);
		if (!ok) {
			continue;
		}
		if (out_k1 < 0) {
			out_k1 = key;
		} else {
			out_k2 = key;
			break;
		}
	}
}

int64_t BeltLinesNative::hsw_batch(const PackedInt64Array &records, Object *router_obj, bool deltas, bool async_on) {
	if (records.size() < 11) {
		return 0;
	}
	if (!async_on) {
		sync();
	}
	const BeltLaneRouterNative *rt = Object::cast_to<const BeltLaneRouterNative>(router_obj);
	constexpr uint64_t PROV_HSW = PROVISIONAL | (uint64_t(1) << 49);
	std::vector<int64_t> sched;
	int64_t applied = 0;
	int64_t v[11] = {};
	const int64_t sz = records.size();
	auto emit_revoke_uids = [&](const HswSwing &sw, int64_t at_tick) {
		for (const HswPut &pp : sw.prov_puts) {
			if (pp.put_t < at_tick) {
				continue;
			}
			const uint64_t pu = pp.uid;
			// Cancel any not-yet-applied puts emitted in this same batch for `pu`.
			bool cancelled_in_batch = false;
			for (size_t si = 0; si + 8 <= sched.size(); si += 8) {
				if (sched[si] == 0 && uint64_t(sched[si + 4]) == pu) {
					sched[si] = -999; // skip marker erased below
					cancelled_in_batch = true;
				}
			}
			const int64_t take_t = std::max<int64_t>(at_tick, 0);
			const int64_t cur_tick = async_on ? done_tick_.load(std::memory_order_acquire) : eng.tick();
			if (!cancelled_in_batch || cur_tick >= take_t) {
				const int64_t row[8] = { 2, take_t, sw.drop_key, 0, int64_t(pu), 0, 0, 0 };
				sched.insert(sched.end(), row, row + 8);
			}
			hsw_revoked_n_++;
		}
	};
	for (int64_t i = 0; i + 10 < sz; i += 11) {
		for (int j = 0; j < 11; ++j) {
			v[j] = deltas ? (v[j] + records[i + j]) : records[i + j];
		}
		const int64_t kind = v[0];
		const int64_t unit = v[1];
		const int64_t at_tick = v[2];
		const int64_t item = v[3];
		const int64_t count = v[4];
		const int64_t quality = v[5];
		const int64_t ticks = v[6];
		const int64_t belt = v[7];
		const int64_t line = v[8];
		const int64_t place = v[9];
		const int64_t since = v[10];
		if (unit <= 0) {
			continue;
		}
		auto ins_touch = hsw_ins_.find(unit);
		if (ins_touch != hsw_ins_.end() && at_tick > ins_touch->second.last_tick) {
			ins_touch->second.last_tick = at_tick;
		}
		auto ie_it = hsw_ie_live_.find(unit);
		if (kind != 5 && ie_it != hsw_ie_live_.end() && at_tick <= ie_it->second) {
			hsw_skipped_n_++;
			continue;
		}
		if (kind == 1) {
			if (belt <= 0 || count <= 0) {
				continue;
			}
			const int64_t land_tick = at_tick + std::max<int64_t>(0, ticks);
			auto prev_it = hsw_swings_.find(unit);
			if (prev_it != hsw_swings_.end()) {
				const HswSwing &prev = prev_it->second;
				if (!prev.voided && prev.start_tick == at_tick && prev.land_tick == land_tick &&
						prev.belt == belt && prev.rem == count) {
					continue; // exact duplicate forecast
				}
				const bool same_or_unlanded = prev.voided || prev.prov_puts.empty() || at_tick <= prev.land_tick;
				if (same_or_unlanded) {
					emit_revoke_uids(prev, at_tick);
				}
				hsw_swings_.erase(prev_it);
			}
			int64_t drop_key = -1, drop_pos = -1;
			if (!hsw_resolve_drop(rt, unit, belt, line, place, drop_key, drop_pos)) {
				hsw_skipped_n_++;
				continue;
			}
			if (!async_on && eng.det_cfg.on()) {
				const int32_t dpi_chk = eng.piece_index(drop_key);
				if (dpi_chk >= 0 && eng.pieces[size_t(dpi_chk)].stopped) {
					eng.queue_bp_verify_ask(drop_key);
					hsw_blocked_n_++;
					continue;
				}
			}
			int64_t belt_stack = 1;
			auto stack_it = hsw_ins_stack_.find(unit);
			if (stack_it != hsw_ins_stack_.end()) {
				belt_stack = std::max<int64_t>(stack_it->second, 1);
			} else {
				auto ins_it = hsw_ins_.find(unit);
				if (ins_it != hsw_ins_.end()) {
					belt_stack = std::max<int64_t>(ins_it->second.belt_stack, 1);
				}
			}
			int64_t drop_speed = 8;
			if (rt != nullptr && rt->lane_rec_ptr(drop_key) != nullptr) {
				drop_speed = std::max<int64_t>(1, (*rt->lane_rec_ptr(drop_key))[3]);
			} else if (!async_on) {
				const int32_t dpi = eng.piece_index(drop_key);
				if (dpi >= 0 && eng.pieces[size_t(dpi)].speed > 0) {
					drop_speed = std::max<int64_t>(1, int64_t(eng.pieces[size_t(dpi)].speed));
				}
			}
			const int64_t slot_ticks = std::max<int64_t>(1, (64 + drop_speed - 1) / drop_speed);
			HswSwing sw;
			sw.seq = ++hsw_next_seq_;
			sw.unit = unit;
			sw.item = item;
			sw.rem = count;
			sw.quality = quality;
			sw.belt = belt;
			sw.line = line;
			sw.place = place;
			sw.start_tick = at_tick;
			sw.land_tick = land_tick;
			sw.since = since;
			sw.drop_key = drop_key;
			sw.drop_pos = drop_pos;
			int64_t rem = count;
			int64_t step_off = 0;
			while (rem > 0) {
				const int64_t drop = std::min<int64_t>(rem, belt_stack);
				const uint64_t uid = PROV_HSW | (++hsw_next_uid_);
				const int64_t put_t = land_tick + step_off * slot_ticks;
				sw.prov_puts.push_back(HswPut{ uid, put_t });
				const int64_t row[8] = { 0, put_t, drop_key, drop_pos, int64_t(uid), item, drop, 0 };
				sched.insert(sched.end(), row, row + 8);
				rem -= drop;
				step_off++;
				hsw_puts_n_++;
			}
			hsw_swings_[unit] = std::move(sw);
			hsw_swings_n_++;
			applied++;
		} else if (kind == 2) {
			if (belt <= 0 || count <= 0) {
				continue;
			}
			int64_t k1 = -1, k2 = -1;
			hsw_resolve_take(rt, unit, belt, line, k1, k2);
			if (k1 <= 0) {
				hsw_skipped_n_++;
				continue;
			}
			const int64_t row[8] = { 7, at_tick, k1, 0, 0, item, std::max<int64_t>(1, count), k2 };
			sched.insert(sched.end(), row, row + 8);
			if (!async_on && eng.det_cfg.bp_on()) {
				const int64_t land_tick = at_tick + std::max<int64_t>(0, ticks);
				for (int64_t pk : { k1, k2 }) {
					if (pk > 0) {
						const int32_t li = eng.line_of_piece(pk);
						if (li >= 0) {
							Line &L = eng.lines[size_t(li)];
							if (L.bp.ins_next_take_tick < eng.tick() || land_tick < L.bp.ins_next_take_tick) {
								L.bp.ins_next_take_tick = land_tick;
							}
							L.bp.computed_tick = -1;
						}
					}
				}
			}
			hsw_takes_n_++;
			applied++;
		} else if (kind == 3) {
			hsw_blocked_n_++;
			auto it = hsw_swings_.find(unit);
			if (it != hsw_swings_.end()) {
				it->second.voided = true;
				it->second.seq = ++hsw_next_seq_;
				emit_revoke_uids(it->second, at_tick);
				if (!async_on && eng.det_cfg.on() && it->second.drop_key >= 0) {
					eng.queue_bp_verify_ask(it->second.drop_key);
				}
			}
			applied++;
		} else if (kind == 4) {
			hsw_landed_n_++;
			hsw_next_seq_++;
			auto it = hsw_swings_.find(unit);
			if (it != hsw_swings_.end()) {
				emit_revoke_uids(it->second, at_tick);
				hsw_swings_.erase(it);
			}
			applied++;
		} else if (kind == 5) {
			hsw_gone_n_++;
			hsw_next_seq_++;
			auto it = hsw_swings_.find(unit);
			if (it != hsw_swings_.end()) {
				emit_revoke_uids(it->second, at_tick);
				hsw_swings_.erase(it);
			}
			applied++;
		}
	}
	if (!sched.empty()) {
		std::vector<int64_t> compact;
		compact.reserve(sched.size());
		for (size_t si = 0; si + 8 <= sched.size(); si += 8) {
			if (sched[si] == -999) {
				continue;
			}
			compact.insert(compact.end(), sched.begin() + int64_t(si), sched.begin() + int64_t(si + 8));
		}
		if (!compact.empty()) {
			if (async_on) {
				schedule_async_raw(compact, std::vector<int64_t>(), false, true);
			} else {
				schedule_now(compact.data(), int64_t(compact.size()), true);
				done_tick_.store(eng.tick(), std::memory_order_release);
			}
		}
	}
	hsw_prune(async_on ? done_tick_.load(std::memory_order_acquire) : eng.tick());
	return applied;
}
