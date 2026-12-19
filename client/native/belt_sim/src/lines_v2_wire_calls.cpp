// See lines_v2_wire_calls.h. GPL-3.0 like the rest of Zenith.

#include "lines_v2_wire_calls.h"

namespace lines_v2 {

bool JunctionCalls::log_on = false;

std::vector<CallRec> &JunctionCalls::calls_log() {
	static std::vector<CallRec> v;
	return v;
}

#ifdef LINES_V2_M2_ENGINE
bool JunctionCalls::live() { return true; }
#else
bool JunctionCalls::live() { return false; }
#endif

bool JunctionCalls::add_fate(Engine &eng, int32_t side, const FateReq &f) {
	bool ok = false;
#ifdef LINES_V2_M2_ENGINE
	Fate x;
	x.uid = f.uid;
	x.out = f.out;
	x.not_before = f.not_before;
	x.at = f.at;
	x.expire = f.expire;
	ok = eng.add_fate(side, false, x);
#else
	(void)eng;
#endif
	if (log_on) {
		CallRec r;
		r.kind = CALL_FATE;
		r.side = side;
		r.uid = f.uid;
		r.a = f.at;
		r.b = f.not_before;
		r.out = f.out;
		r.accepted = ok;
		calls_log().push_back(r);
	}
	return ok;
}

bool JunctionCalls::add_hold(Engine &eng, int32_t side, int32_t half, int64_t from, int64_t until, uint64_t front,
		bool force_front) {
	bool ok = false;
#ifdef LINES_V2_M2_ENGINE
	ok = eng.add_hold(side, half, from, until, front, force_front);
#else
	(void)eng;
	(void)front;
	(void)force_front;
#endif
	if (log_on) {
		CallRec r;
		r.kind = CALL_HOLD;
		r.side = side;
		r.half = half;
		r.a = from;
		r.b = until;
		r.accepted = ok;
		calls_log().push_back(r);
	}
	return ok;
}

void JunctionCalls::end_hold(Engine &eng, int32_t side, int32_t half, int64_t until, bool all, bool cancel_finite) {
#ifdef LINES_V2_M2_ENGINE
	eng.end_hold(side, half, until, all, cancel_finite);
#else
	(void)eng;
	(void)all;
	(void)cancel_finite;
#endif
	if (log_on) {
		CallRec r;
		r.kind = CALL_END_HOLD;
		r.side = side;
		r.half = half;
		r.a = until;
		r.accepted = true;
		calls_log().push_back(r);
	}
}

void JunctionCalls::begin_batch(Engine &eng) {
#ifdef LINES_V2_M2_ENGINE
	eng.begin_junction_batch();
#else
	(void)eng;
#endif
}

void JunctionCalls::end_batch(Engine &eng) {
#ifdef LINES_V2_M2_ENGINE
	eng.end_junction_batch();
#else
	(void)eng;
#endif
}

bool JunctionCalls::relabel(Engine &eng, int64_t tick, int64_t piece, uint64_t from, uint64_t to) {
	bool ok = true;
#ifdef LINES_V2_M2_ENGINE
	ok = eng.relabel(from, to);
#else
	Event e;
	e.tick = tick;
	e.kind = EV_RENAME;
	e.piece = piece;
	e.uids = { from, to };
	eng.apply_now(e);
#endif
	(void)tick;
	(void)piece;
	if (log_on) {
		CallRec r;
		r.kind = CALL_RELABEL;
		r.uid = from;
		r.uid2 = to;
		r.accepted = ok;
		calls_log().push_back(r);
	}
	return ok;
}

} // namespace lines_v2
