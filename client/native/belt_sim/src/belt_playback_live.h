#pragma once
// Belt playback drawn live (--belt-playback=live, Experimental, group belt-playback): the bridge's `pb` readings of the
// lanes near the camera (docs/PROTOCOL.md), kept per item, and where an item is between two of them. Belt v2 draws every
// item this has no reading for; belt_lines_draw_live.cpp decides which of the two draws an item, and slides the change.
//
// Who owns what:
//   Inbox    any thread, its own lock, held only to append or swap a list. Messages come on the main thread
//            (BeltPlaybackLive::take), the drawing's frame takes them all at its start.
//   Store    the drawing's frame, one thread at a time (a pool thread with --belt-v2-frame-thread); no lock. While v2's
//            items are placed in chunks on the pool, the store is only read (LiveDraw).
//   Net      made once by the thread that captures the engine, never changed after: shared with the frame's snapshot.
//   Stats    copied out under their own lock at the frame's end.
// Plain C++ (no Godot types). Units: 1/256 tile, ticks. GPL-3.0 like the rest of Zenith.

#include <cstdint>
#include <mutex>
#include <unordered_map>
#include <vector>

#include "flat_map64.h"

namespace beltlive {

constexpr int64_t NO_TICK = INT64_MIN / 4;

// Belt v2's lanes and what each leads into, by piece index (the engine's, as the frame's snapshot has them).
struct Net {
	std::vector<int64_t> key;
	std::vector<int32_t> length, speed, line;
	std::vector<uint8_t> splitter; // 1 an input of one, 2 an output
	std::vector<uint32_t> next_at, prev_at; // [piece] .. [piece + 1] in the lists below
	std::vector<int32_t> next, next_entry; // entry: the place on the lane led into where an item arrives
	std::vector<int32_t> prev, prev_entry; // the same links from the other end
	lines_v2::FlatMap64<int64_t> by_key;
	uint64_t gen = 0;

	struct Link {
		int32_t from, to, entry;
	};
	size_t size() const { return key.size(); }
	int32_t find(int64_t k) const {
		auto it = by_key.find(k);
		return it ? it->second : -1;
	}
	void link(std::vector<Link> &links); // fills the lists; doubles are dropped
};

struct Spot {
	int32_t piece = -1;
	double place = 0.0;
};

struct Way {
	std::vector<int32_t> pieces, entries; // both ends included; entries[0] unused
	int32_t sum = 0; // the entries added up
	int32_t speed = 0; // the fastest lane's
	bool splitter = false;
	bool found = false;
};

// The ways between lanes, breadth first over a Net, remembered until it is another one.
class Ways {
public:
	void set_net(const Net *net);
	const Way &between(int32_t from, int32_t to); // one thread; the answer stays where it is until set_net
	// Any thread. How far `a` has to go along the belt to be at `b` (negative: `a` is ahead). False: no way within 8 lanes.
	bool distance(const Spot &a, const Spot &b, double &out);
	// `s` moved back by `off` (negative: on), over lane ends. `hint`: the lane it was drawn on, for a fork.
	Spot shift(Spot s, double off, int32_t hint) const;

private:
	const Net *net_ = nullptr;
	uint64_t gen_ = 0;
	std::unordered_map<uint64_t, Way> ways_;
	std::vector<uint32_t> seen_;
	uint32_t stamp_ = 0;
	struct Seen {
		int32_t piece, entry, came, depth; // came: the place in the queue it was reached from
	};
	std::vector<Seen> queue_;
	std::mutex mx_; // distance()'s: a change-over's, a few a frame
};

struct Msg {
	int64_t k = 0;
	int32_t e = 6, part = 1, parts = 1;
	uint8_t forget = 0; // first: 1 every lane and kind (the bridge stopped or started anew), 2 another game: all of it
	bool reading = false; // false: only `forget`
	std::vector<int64_t> kinds; // uid, item, stack
	std::vector<int64_t> gone; // lane keys
	std::vector<int64_t> lanes; // key, count, (uid, place) x count
};

class Inbox {
public:
	void put(Msg &&m);
	void take(std::vector<Msg> &out); // `out` is emptied first; its room is kept for the next messages

private:
	static constexpr size_t MOST = 1200; // nobody draws: start again rather than grow
	std::mutex mx_;
	std::vector<Msg> list_;
};

struct Stats {
	int64_t frames = 0;
	int64_t drawn = 0, drawn_v2 = 0; // in the last frame
	int64_t swaps = 0, over_quarter = 0, over_tile = 0; // change-overs, by the offset they began with
	double offset_max = 0.0; // 1/256 tile, of those slid
	int64_t no_kind = 0; // item-frames left to v2 for want of a kind
	int64_t carried = 0; // item-frames drawn past the last reading
	int64_t edge_v2 = 0; // item-frames v2 drew on a lane read: its item came over the edge, or took over there
	int64_t no_way = 0; // no way known between two lanes an item was on
	int64_t lanes = 0, covered = 0, items = 0; // now
	int64_t us_median = 0, us_p99 = 0, us_max = 0, us_live_median = 0; // of the last frames; live: playback's own share
};

struct Sight {
	int64_t k = NO_TICK;
	int32_t lane = -1; // index in Store::lanes
	int32_t place = 0;
};

// Where one system drew an item last, and the slide after it took the item over from the other.
struct Trail {
	int64_t frame = -1;
	int64_t key = 0;
	double place = 0.0;
	double slide = 0.0; // 0: none
	double slide_from = 0.0; // the drawn tick it began at
};

// How an item goes from one reading on.
struct Move {
	Spot from;
	int64_t t0 = 0;
	double dt = 0.0; // to the next reading; 0: none, `rate` for at most `carry` ticks
	double along = 0.0; // to the next reading's place
	double ease = 0.0; // the share at true belt speed
	bool early = true; // it: at the start of the stretch, else at its end
	double rate = 0.0;
	double carry = 0.0;
	double knee = -1.0, first = 0.0; // >= 0: through a splitter, `first` along to its input's front until then, the rest after
	const Way *way = nullptr; // over lane ends (none: it stays on its lane, or goes on by the Net)
};

enum Plan : uint8_t {
	PLAN_NONE = 0, // no reading that holds now: v2's, by the rules for its lane
	PLAN_DRAW = 1, // playback draws it
	PLAN_MAYBE = 2, // it went onto a lane not read: v2's if v2 has an item there, else playback carries it on
	PLAN_NO_KIND = 3, // v2's anywhere
	PLAN_SOON = 4, // first read just after now: v2's if v2 has it already
};

struct Slot {
	static constexpr int SIGHTS = 14;
	int64_t uid = -1; // -1 free
	int64_t kept = NO_TICK; // the newest tick it was told on
	int32_t kind = 0, stack = 1;
	bool kind_known = false;
	uint8_t n = 0;
	Sight sights[SIGHTS]; // by tick
	// this frame's (plan_frame says which)
	int64_t plan_frame = -1;
	Plan plan = PLAN_NONE;
	bool carried = false;
	Move move;
	Spot now; // where playback has it (PLAN_DRAW and PLAN_MAYBE), or will (PLAN_SOON)
	bool given = false; // v2 drew it this frame
	Trail trail;
	int64_t changed = -1; // the frame it changed hands in
};

class Store {
public:
	static constexpr double SLIDE_TICKS = 15.0;
	static constexpr int64_t FAR_READINGS = 40; // two readings further apart than this don't belong together

	struct Entry {
		int32_t slot = -1;
		int32_t place = 0;
	};
	struct Reading {
		int64_t k = NO_TICK;
		bool known = false; // false: the lane was not listed and what it had before is not known either
		bool silent = false; // its tick came whole without the lane: as at the two readings before
		std::vector<Entry> items;
	};
	struct Lane {
		static constexpr size_t READINGS = 16;
		int64_t key = -1; // -1 free
		int32_t phase = 0;
		int64_t since = NO_TICK; // listed first (again) at
		int64_t listed = NO_TICK; // listed last at
		int64_t gone = INT64_MAX; // left at
		std::vector<Reading> readings; // by tick
		// this frame's
		int32_t piece = -1;
		int64_t before = NO_TICK, after = NO_TICK; // the known readings either side of the drawn tick
		bool covered = false;
	};

	std::vector<Lane> lanes;
	std::vector<Slot> slots;
	std::vector<int32_t> active; // the slots with a plan this frame
	Ways ways;
	Stats stats;
	int64_t frame = 0;
	double drawn = -1.0e18, drawn_before = -1.0e18;
	bool steady = false; // the frame before drew a tick just before this one's

	void take(std::vector<Msg> &msgs);
	// Everything decided for the drawn tick: lanes covered, each slot's plan and move.
	void begin(double drawn_tick, const Net *net);
	int32_t find(int64_t uid) const {
		auto it = by_uid_.find(uid);
		return it ? it->second : -1;
	}
	// Whether a lane (a piece) is covered; the tick of its last reading before the drawn one.
	bool covered(int32_t piece) const { return piece >= 0 && size_t(piece) < cover_.size() && cover_[size_t(piece)] != 0; }
	// Whether a lane came in or left this frame: its whole row changes hands at once.
	bool turned(int32_t piece) const { return piece >= 0 && size_t(piece) < turned_.size() && turned_[size_t(piece)] != 0; }
	int64_t read_at(int32_t piece) const { return covered(piece) ? lanes[size_t(cover_[size_t(piece)] - 1)].before : NO_TICK; }
	// Three lanes or less from where covered lanes meet others; and whether the frame before covered it.
	bool zone(int32_t piece) const { return piece >= 0 && size_t(piece) < zone_.size() && zone_[size_t(piece)] != 0; }
	Plan plan_of(const Slot &s) const { return s.plan_frame == frame ? s.plan : PLAN_NONE; }
	Spot spot(const Move &m, double t, int32_t *entry = nullptr) const; // entry: where it came onto that lane (-1: before)
	// The place to draw an item at that its system has at `now` (and had at `then`, the frame before): `from`, the other
	// system's trail, when it takes it over just now, begins the slide. Not for two threads and one trail.
	struct Shift {
		bool moved = false;
		Spot at;
		int8_t swap = 0; // 1 slid, 2 over a quarter tile, 3 over a tile (not slid), 4 no way (not slid)
		double offset = 0.0;
	};
	Shift follow(Trail &own, const Trail *from, const Spot &now, const Spot &then, Ways &w) const;
	Spot where(const Trail &t) const { return Spot{ net_ != nullptr ? net_->find(t.key) : -1, t.place }; }
	// Where follow() will put it if it takes over from nobody.
	Spot drawn_at(const Trail &own, const Spot &now) const;
	bool fresh(const Trail &t) const { return steady && t.frame == frame - 1; } // drawn the frame before
	void count(const Shift &s);
	const Net *net() const { return net_; }

private:
	static constexpr int64_t KEEP_KINDS = 1260;
	static constexpr int TICKS = 256;
	struct Tick {
		int64_t k = NO_TICK;
		int32_t parts = 0;
		uint64_t had = 0;
		bool whole = false;
	};
	lines_v2::FlatMap64<int64_t> by_uid_, by_key_;
	std::vector<int32_t> free_slots_, free_lanes_;
	std::vector<int32_t> cover_; // piece -> lane index + 1, 0 not covered
	std::vector<int32_t> cover_set_;
	std::vector<uint8_t> turned_; // by piece
	std::vector<int32_t> turned_set_;
	Tick ticks_[TICKS];
	std::vector<uint8_t> zone_; // by piece
	std::vector<int32_t> zone_set_, zone_cover_; // the pieces of it; the covered ones it was made for
	const Net *net_ = nullptr;
	uint64_t net_gen_ = 0;
	Reading late_; // where a reading older than those kept goes
	int64_t newest_ = NO_TICK, pruned_ = NO_TICK, first_ = NO_TICK; // first_: read since playback began
	int32_t e_ = 6;

	void forget(bool all);
	void read(const Msg &m);
	int32_t slot_of(int64_t uid, int64_t k);
	int32_t lane_of(int64_t key, int64_t k);
	Reading &reading_at(Lane &l, int64_t k);
	void known(int32_t li, const Reading &r);
	void not_listed(int32_t li, int64_t k);
	void settle(int32_t li);
	void prune();
	void plan(Slot &s);
	bool enter(Slot &s, const Sight &to); // the plan of an item first read after the drawn tick
	void make_zone();
	int64_t read_after(const Lane &l, int64_t k) const; // its next known reading, NO_TICK none
	double measured(const Slot &s, int i) const; // the speed it came to its sighting i with
	// When an item goes over from a splitter's input to its output between its sightings i and i + 1, `w` apart: ticks
	// after the first (on the output from just after it); < 0 can't say. `first`: how far it is to the input's front.
	double over(const Slot &s, int i, const Way &w, int depth, double &first);
	// Whether an item last read on `piece` at `k`, and not at `next`, was taken off it: every lane it leads to was read
	// so often until then that it would have been seen there. `to`: where it was read next (none: nullptr).
	bool taken(int32_t piece, int64_t k, int64_t next, const Sight *to) const;
	bool leads_on(int32_t piece) const { return net_->next_at[size_t(piece) + 1] > net_->next_at[size_t(piece)]; }
};

// What the messages' side and the drawing share.
struct Live {
	Inbox inbox;
	Store store; // the frame's
	std::mutex stats_mx;
	Stats stats; // the last frame's copy
};

} // namespace beltlive
