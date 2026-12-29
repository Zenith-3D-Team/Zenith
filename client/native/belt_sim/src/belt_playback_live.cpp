// The live playback's readings and what they say of the drawn tick: see belt_playback_live.h. GPL-3.0 like the rest of
// Zenith.

#include "belt_playback_live.h"

#include <algorithm>
#include <cmath>
#include <utility>

namespace beltlive {

namespace {
constexpr int32_t WAY_LANES = 8; // the most ends an item is followed over between two readings
constexpr double SPACE = 64.0; // an item's room on a lane
constexpr double EASE = 0.3; // A1: 70% evenly, 30% at the belt's speed (docs/BELT-PLAYBACK-PLAN.md)

int64_t phase_of(int64_t k, int32_t e) {
	return ((k % e) + e) % e;
}
} // namespace

// ------------------------------------------------------------------ the map

void Net::link(std::vector<Link> &links) {
	const size_t n = key.size();
	auto fill = [&](bool back, std::vector<uint32_t> &at, std::vector<int32_t> &to, std::vector<int32_t> &entry) {
		std::sort(links.begin(), links.end(), [back](const Link &a, const Link &b) {
			const int32_t a0 = back ? a.to : a.from, a1 = back ? a.from : a.to;
			const int32_t b0 = back ? b.to : b.from, b1 = back ? b.from : b.to;
			return a0 != b0 ? a0 < b0 : a1 < b1;
		});
		links.erase(std::unique(links.begin(), links.end(), [](const Link &a, const Link &b) {
			return a.from == b.from && a.to == b.to;
		}), links.end());
		at.assign(n + 1, 0);
		to.clear();
		entry.clear();
		size_t q = 0;
		for (size_t i = 0; i < n; ++i) {
			at[i] = uint32_t(to.size());
			for (; q < links.size() && size_t(back ? links[q].to : links[q].from) == i; ++q) {
				to.push_back(back ? links[q].from : links[q].to);
				entry.push_back(links[q].entry);
			}
		}
		at[n] = uint32_t(to.size());
	};
	fill(false, next_at, next, next_entry);
	fill(true, prev_at, prev, prev_entry);
}

void Ways::set_net(const Net *net) {
	if (net == net_ && (net == nullptr || net->gen == gen_)) {
		return;
	}
	net_ = net;
	gen_ = net != nullptr ? net->gen : 0;
	ways_.clear();
	seen_.assign(net != nullptr ? net->size() : 0, 0);
	stamp_ = 0;
}

const Way &Ways::between(int32_t from, int32_t to) {
	const uint64_t id = (uint64_t(uint32_t(from)) << 32) | uint32_t(to);
	auto it = ways_.find(id);
	if (it != ways_.end()) {
		return it->second;
	}
	Way &w = ways_[id];
	if (net_ == nullptr || from < 0 || to < 0 || size_t(from) >= net_->size() || size_t(to) >= net_->size()) {
		return w;
	}
	stamp_++;
	queue_.clear();
	queue_.push_back({ from, 0, -1, 0 });
	seen_[size_t(from)] = stamp_;
	int32_t hit = -1;
	for (size_t q = 0; q < queue_.size() && hit < 0; ++q) {
		const Seen at = queue_[q];
		if (at.depth >= WAY_LANES) {
			break;
		}
		for (uint32_t i = net_->next_at[size_t(at.piece)]; i < net_->next_at[size_t(at.piece) + 1]; ++i) {
			const int32_t o = net_->next[i];
			if (seen_[size_t(o)] == stamp_) {
				continue;
			}
			seen_[size_t(o)] = stamp_;
			queue_.push_back({ o, net_->next_entry[i], int32_t(q), at.depth + 1 });
			if (o == to) {
				hit = int32_t(queue_.size()) - 1;
				break;
			}
		}
	}
	if (hit < 0) {
		return w;
	}
	for (int32_t q = hit; q >= 0; q = queue_[size_t(q)].came) {
		w.pieces.push_back(queue_[size_t(q)].piece);
		w.entries.push_back(queue_[size_t(q)].entry);
	}
	std::reverse(w.pieces.begin(), w.pieces.end());
	std::reverse(w.entries.begin(), w.entries.end());
	for (size_t q = 0; q < w.pieces.size(); ++q) {
		const size_t p = size_t(w.pieces[q]);
		w.sum += w.entries[q];
		w.speed = std::max(w.speed, net_->speed[p]);
		w.splitter = w.splitter || net_->splitter[p] != 0;
	}
	w.found = true;
	return w;
}

bool Ways::distance(const Spot &a, const Spot &b, double &out) {
	if (a.piece == b.piece) {
		out = a.place - b.place;
		return a.piece >= 0;
	}
	std::lock_guard<std::mutex> lk(mx_);
	const Way &on = between(a.piece, b.piece);
	const bool ahead = on.found;
	const double d_on = a.place + on.sum - b.place;
	const Way &back = between(b.piece, a.piece);
	const double d_back = -(b.place + back.sum - a.place);
	if (!ahead && !back.found) {
		return false;
	}
	out = !back.found || (ahead && std::fabs(d_on) <= std::fabs(d_back)) ? d_on : d_back;
	return true;
}

Spot Ways::shift(Spot s, double off, int32_t hint) const {
	if (net_ == nullptr || s.piece < 0) {
		return s;
	}
	s.place += off;
	for (int step = 0; step < 4 && s.place < 0.0; ++step) {
		const uint32_t a = net_->next_at[size_t(s.piece)], b = net_->next_at[size_t(s.piece) + 1];
		if (a == b) {
			break;
		}
		uint32_t pick = a;
		for (uint32_t i = a; i < b; ++i) {
			pick = net_->next[i] == hint ? i : pick;
		}
		s.place += net_->next_entry[pick];
		s.piece = net_->next[pick];
	}
	for (int step = 0; step < 4; ++step) {
		// back over the lane's end: the way it was drawn on, else the lane that runs straight into it
		const double length = net_->length[size_t(s.piece)];
		const uint32_t a = net_->prev_at[size_t(s.piece)], b = net_->prev_at[size_t(s.piece) + 1];
		int64_t pick = -1;
		for (uint32_t i = a; i < b; ++i) {
			if (net_->prev[i] == hint && s.place > net_->prev_entry[i]) {
				pick = i;
				break;
			}
			if (pick < 0 && s.place > length && net_->prev_entry[i] >= length) {
				pick = i;
			}
		}
		if (pick < 0) {
			for (uint32_t i = a; i < b && s.place > length; ++i) {
				pick = i;
			}
		}
		if (pick < 0) {
			break;
		}
		s.place -= net_->prev_entry[size_t(pick)];
		s.piece = net_->prev[size_t(pick)];
	}
	s.place = std::min(std::max(s.place, 0.0), double(net_->length[size_t(s.piece)]));
	return s;
}

// ------------------------------------------------------------------ messages

void Inbox::put(Msg &&m) {
	std::lock_guard<std::mutex> lk(mx_);
	if (list_.size() >= MOST) {
		list_.clear();
		m.forget = std::max<uint8_t>(m.forget, 1);
	}
	list_.push_back(std::move(m));
}

void Inbox::take(std::vector<Msg> &out) {
	out.clear();
	std::lock_guard<std::mutex> lk(mx_);
	out.swap(list_);
}

void Store::take(std::vector<Msg> &msgs) {
	for (Msg &m : msgs) {
		if (m.forget != 0) {
			forget(m.forget > 1);
		}
		if (m.reading) {
			read(m);
		}
	}
	if (newest_ - pruned_ >= 60 || newest_ < pruned_) {
		prune();
	}
}

void Store::forget(bool all) {
	lanes.clear();
	free_lanes_.clear();
	by_key_.clear();
	for (Tick &t : ticks_) {
		t = Tick();
	}
	for (int32_t p : cover_set_) {
		if (size_t(p) < cover_.size()) {
			cover_[size_t(p)] = 0;
		}
	}
	cover_set_.clear();
	newest_ = pruned_ = first_ = NO_TICK;
	for (size_t i = 0; i < slots.size(); ++i) {
		Slot &s = slots[i];
		if (s.uid < 0) {
			continue;
		}
		s.n = 0;
		s.kind_known = false;
		s.kept = NO_TICK;
		if (all || s.trail.frame < frame) { // (one drawn just now is slid to where v2 has it)
			by_uid_.erase(s.uid);
			s.uid = -1;
			free_slots_.push_back(int32_t(i));
		}
	}
	if (all) {
		steady = false;
		drawn = -1.0e18;
	}
}

int32_t Store::slot_of(int64_t uid, int64_t k) {
	auto it = by_uid_.find(uid);
	int32_t i = it ? it->second : -1;
	if (i < 0) {
		if (free_slots_.empty()) {
			i = int32_t(slots.size());
			slots.emplace_back();
		} else {
			i = free_slots_.back();
			free_slots_.pop_back();
			slots[size_t(i)] = Slot();
		}
		slots[size_t(i)].uid = uid;
		by_uid_.emplace(uid, i);
	}
	slots[size_t(i)].kept = std::max(slots[size_t(i)].kept, k);
	return i;
}

int32_t Store::lane_of(int64_t key, int64_t k) {
	auto it = by_key_.find(key);
	int32_t i = it ? it->second : -1;
	if (i < 0) {
		if (free_lanes_.empty()) {
			i = int32_t(lanes.size());
			lanes.emplace_back();
		} else {
			i = free_lanes_.back();
			free_lanes_.pop_back();
			lanes[size_t(i)] = Lane();
		}
		by_key_.emplace(key, i);
		Lane &l = lanes[size_t(i)];
		l.key = key;
		l.since = k;
		l.piece = net_ != nullptr ? net_->find(key) : -1;
	}
	Lane &l = lanes[size_t(i)];
	if (l.gone <= k) { // (back again: what it had before it left says nothing now)
		l.gone = INT64_MAX;
		l.since = k;
	}
	l.since = std::min(l.since, k);
	l.listed = std::max(l.listed, k);
	l.phase = int32_t(phase_of(k, e_));
	return i;
}

Store::Reading &Store::reading_at(Lane &l, int64_t k) {
	std::vector<Reading> &v = l.readings;
	size_t at = v.size();
	while (at > 0 && v[at - 1].k >= k) {
		--at;
	}
	if (at < v.size() && v[at].k == k) {
		return v[at];
	}
	Reading r;
	if (v.size() >= Lane::READINGS) {
		if (at == 0) {
			late_ = Reading();
			late_.k = k;
			return late_;
		}
		r = std::move(v.front()); // (its list's room is used again)
		v.erase(v.begin());
		--at;
	}
	r.k = k;
	r.known = r.silent = false;
	r.items.clear();
	return *v.insert(v.begin() + int64_t(at), std::move(r));
}

// A reading's items, put into their slots' sightings by tick.
void Store::known(int32_t li, const Reading &r) {
	for (const Entry &x : r.items) {
		Slot &s = slots[size_t(x.slot)];
		s.kept = std::max(s.kept, r.k);
		int at = s.n;
		while (at > 0 && s.sights[at - 1].k >= r.k) {
			--at;
		}
		if (at < s.n && s.sights[at].k == r.k) {
			s.sights[at] = Sight{ r.k, li, x.place };
			continue;
		}
		if (s.n == Slot::SIGHTS) {
			if (at == 0) {
				continue;
			}
			std::move(s.sights + 1, s.sights + at, s.sights);
			s.sights[at - 1] = Sight{ r.k, li, x.place };
			continue;
		}
		std::move_backward(s.sights + at, s.sights + s.n, s.sights + s.n + 1);
		s.sights[at] = Sight{ r.k, li, x.place };
		s.n++;
	}
}

// The lane was due on a tick that came whole and isn't in it: as at its last reading. And as at the one before that: a
// lane that changed is listed twice. So one lost message between is made good too.
void Store::not_listed(int32_t li, int64_t k) {
	Lane &l = lanes[size_t(li)];
	{
		Reading &r = reading_at(l, k);
		if (r.known && !r.silent) {
			return;
		}
		r.silent = true;
		if (r.known) {
			return;
		}
	}
	const size_t n = l.readings.size();
	if (n >= 3 && l.readings[n - 1].k == k && l.readings[n - 2].k == k - e_ && l.readings[n - 2].known &&
			l.readings[n - 3].k == k - 2 * e_ && l.readings[n - 3].known) {
		Reading &r = l.readings[n - 1];
		r.items = l.readings[n - 2].items;
		r.known = true;
		known(li, r);
		return;
	}
	settle(li);
}

void Store::settle(int32_t li) {
	Lane &l = lanes[size_t(li)];
	int64_t silent[Lane::READINGS];
	int n = 0;
	for (const Reading &r : l.readings) {
		if (r.silent && n < int(Lane::READINGS)) {
			silent[n++] = r.k;
		}
	}
	for (bool more = true; more;) {
		more = false;
		for (int i = 0; i < n; ++i) {
			const Reading *from = nullptr;
			int missing = 0;
			for (int b = 0; b < 3; ++b) {
				const int64_t k = silent[i] - int64_t(b) * e_;
				if (k < l.since || k < l.readings.front().k) {
					continue;
				}
				const Reading *hit = nullptr;
				for (const Reading &r : l.readings) {
					hit = r.k == k && r.known ? &r : hit;
				}
				from = hit != nullptr ? hit : from;
				missing += hit == nullptr ? 1 : 0;
			}
			if (from == nullptr || missing == 0) {
				continue;
			}
			const std::vector<Entry> items = from->items;
			for (int b = 0; b < 3; ++b) {
				const int64_t k = silent[i] - int64_t(b) * e_;
				if (k < l.since || k < l.readings.front().k) {
					continue;
				}
				Reading &r = reading_at(l, k);
				if (!r.known) {
					r.items = items;
					r.known = true;
					known(li, r);
					more = more || &r != &late_;
				}
			}
		}
	}
}

void Store::read(const Msg &m) {
	const int64_t k = m.k;
	e_ = std::max(1, m.e);
	Tick &t = ticks_[size_t(phase_of(k, TICKS))];
	if (t.k > k) {
		return; // (far too late)
	}
	if (t.k != k) {
		t = Tick();
		t.k = k;
	}
	first_ = newest_ == NO_TICK ? k : std::min(first_, k);
	newest_ = std::max(newest_, k);
	for (size_t i = 0; i + 2 < m.kinds.size(); i += 3) {
		Slot &s = slots[size_t(slot_of(m.kinds[i], k))];
		s.kind = int32_t(m.kinds[i + 1]);
		s.stack = int32_t(m.kinds[i + 2]);
		s.kind_known = true;
	}
	for (int64_t key : m.gone) {
		auto it = by_key_.find(key);
		if (it && lanes[size_t(it->second)].listed < k) {
			Lane &l = lanes[size_t(it->second)];
			l.gone = std::min(l.gone, k);
		}
	}
	for (size_t i = 0; i + 1 < m.lanes.size();) {
		const int64_t key = m.lanes[i];
		const size_t n = size_t(std::max<int64_t>(0, m.lanes[i + 1]));
		i += 2;
		if (n > (m.lanes.size() - i) / 2) {
			break;
		}
		const int32_t li = lane_of(key, k);
		Lane &l = lanes[size_t(li)];
		Reading &r = reading_at(l, k);
		if (!r.known || r.silent) {
			r.items.clear();
			for (size_t q = 0; q < n; ++q) {
				r.items.push_back(Entry{ slot_of(m.lanes[i + 2 * q], k), int32_t(m.lanes[i + 2 * q + 1]) });
			}
			r.known = true;
			r.silent = false;
			known(li, r);
			const size_t c = l.readings.size();
			if (l.readings.back().k != k || (c >= 2 && !l.readings[c - 2].known)) {
				settle(li);
			}
		}
		i += 2 * n;
	}
	t.parts = std::max(1, m.parts);
	t.had |= uint64_t(1) << (std::min(std::max(m.part, 1), 64) - 1);
	int32_t had = 0;
	for (uint64_t b = t.had; b != 0; b &= b - 1) {
		had++;
	}
	if (t.whole || had < std::min(t.parts, 64)) {
		return;
	}
	t.whole = true;
	const int32_t phase = int32_t(phase_of(k, e_));
	for (size_t li = 0; li < lanes.size(); ++li) {
		const Lane &l = lanes[li];
		if (l.key >= 0 && l.phase == phase && l.since <= k && l.gone > k) {
			not_listed(int32_t(li), k);
		}
	}
}

void Store::prune() {
	pruned_ = newest_;
	for (size_t i = 0; i < lanes.size(); ++i) {
		Lane &l = lanes[i];
		if (l.key < 0) {
			continue;
		}
		if (l.gone == INT64_MAX && newest_ - l.listed > 10 * e_ + 30) {
			l.gone = newest_; // (its leaving was lost)
		}
		if (l.gone != INT64_MAX && newest_ - l.gone > 200) {
			by_key_.erase(l.key);
			l = Lane();
			free_lanes_.push_back(int32_t(i));
		}
	}
	for (size_t i = 0; i < slots.size(); ++i) {
		Slot &s = slots[i];
		if (s.uid >= 0 && newest_ - s.kept > KEEP_KINDS && s.trail.frame < frame - 1) {
			by_uid_.erase(s.uid);
			s.uid = -1;
			s.n = 0;
			free_slots_.push_back(int32_t(i));
		}
	}
}

// ------------------------------------------------------------------ the drawn tick

void Store::begin(double drawn_tick, const Net *net) {
	frame++;
	drawn_before = drawn;
	drawn = drawn_tick;
	steady = drawn >= drawn_before && drawn - drawn_before <= 30.0;
	const bool other = net != net_ || (net != nullptr && net->gen != net_gen_);
	net_ = net;
	net_gen_ = net != nullptr ? net->gen : 0;
	ways.set_net(net);
	if (other) {
		cover_.assign(net != nullptr ? net->size() : 0, 0);
		cover_set_.clear();
		turned_.assign(cover_.size(), 0);
		turned_set_.clear();
		zone_.assign(cover_.size(), 0);
		zone_set_.clear();
		zone_cover_.clear();
		for (Lane &l : lanes) {
			l.piece = net != nullptr && l.key >= 0 ? net->find(l.key) : -1;
		}
	}
	for (int32_t p : cover_set_) {
		cover_[size_t(p)] = 0;
	}
	cover_set_.clear();
	for (int32_t p : turned_set_) {
		turned_[size_t(p)] = 0;
	}
	turned_set_.clear();
	active.clear();
	stats.lanes = stats.covered = stats.items = 0;
	for (size_t i = 0; i < lanes.size(); ++i) {
		Lane &l = lanes[i];
		if (l.key < 0) {
			continue;
		}
		l.before = l.after = NO_TICK;
		for (const Reading &r : l.readings) {
			if (!r.known) {
				continue;
			}
			if (double(r.k) <= drawn) {
				l.before = r.k;
			} else {
				l.after = r.k;
				break;
			}
		}
		const bool was = l.covered;
		l.covered = l.piece >= 0 && l.before != NO_TICK &&
				(l.after != NO_TICK ? l.after - l.before <= (l.before < l.since && l.after >= l.since ? 2 * e_ : FAR_READINGS)
									: l.gone == INT64_MAX && drawn - double(l.before) <= 2.0 * e_);
		// (told so by the bridge: not when playback starts, or its messages end)
		if (steady && l.covered != was && l.piece >= 0 && (l.covered ? l.since > first_ + e_ : l.gone != INT64_MAX)) {
			turned_[size_t(l.piece)] = 1;
			turned_set_.push_back(l.piece);
		}
		stats.lanes++;
		if (l.covered) {
			cover_[size_t(l.piece)] = int32_t(i) + 1;
			cover_set_.push_back(l.piece);
			stats.covered++;
		}
	}
	if (net_ == nullptr) {
		return;
	}
	if (cover_set_ != zone_cover_) {
		make_zone();
	}
	for (size_t i = 0; i < slots.size(); ++i) {
		Slot &s = slots[i];
		if (s.uid < 0 || s.n == 0 || double(s.kept) < drawn - double(FAR_READINGS)) {
			continue;
		}
		s.plan = PLAN_NONE;
		s.carried = s.given = false;
		plan(s);
		s.plan_frame = frame;
		active.push_back(int32_t(i));
		stats.items++;
		if (s.plan == PLAN_DRAW || s.plan == PLAN_MAYBE) {
			s.now = spot(s.move, drawn);
		}
	}
}

void Store::make_zone() {
	for (int32_t p : zone_set_) {
		zone_[size_t(p)] = 0;
	}
	zone_set_.clear();
	zone_cover_ = cover_set_;
	auto add = [&](int32_t p) {
		if (zone_[size_t(p)] == 0) {
			zone_[size_t(p)] = 1;
			zone_set_.push_back(p);
		}
	};
	auto beside = [&](int32_t p, auto &&f) {
		for (uint32_t i = net_->next_at[size_t(p)]; i < net_->next_at[size_t(p) + 1]; ++i) {
			f(net_->next[i]);
		}
		for (uint32_t i = net_->prev_at[size_t(p)]; i < net_->prev_at[size_t(p) + 1]; ++i) {
			f(net_->prev[i]);
		}
	};
	for (int32_t p : cover_set_) {
		beside(p, [&](int32_t q) {
			if (!covered(q)) {
				add(p);
				add(q);
			}
		});
	}
	size_t from = 0;
	for (int step = 0; step < 2; ++step) {
		const size_t to = zone_set_.size();
		for (; from < to; ++from) {
			beside(zone_set_[from], add);
		}
	}
}

// Read for the first time after the drawn tick: it came over the edge between two readings of its lane, at the belt's
// speed as far as anyone knows. Playback has it from the edge on; an item that can't have come that way (put on the
// belt) waits for its reading.
bool Store::enter(Slot &s, const Sight &to) {
	const int32_t last = lanes[size_t(to.lane)].piece;
	if (last < 0) {
		return false;
	}
	int32_t piece = last;
	double went = -double(to.place), ticks = 0.0;
	for (int step = 0; step < 4; ++step) {
		if (!covered(piece)) {
			return false;
		}
		const size_t p = size_t(piece);
		const uint32_t a = net_->prev_at[p], b = net_->prev_at[p + 1];
		if (a == b) {
			return false;
		}
		uint32_t pick = a;
		for (uint32_t i = a; i < b; ++i) {
			pick = !covered(net_->prev[i]) && net_->prev_entry[i] >= (piece == last ? to.place : 0) ? i : pick;
		}
		went += net_->prev_entry[pick];
		const double speed = std::max(1, net_->speed[p]);
		ticks = went / speed;
		if (went < 0.0 || ticks > double(2 * e_)) {
			return false;
		}
		if (covered(net_->prev[pick])) {
			piece = net_->prev[pick];
			continue;
		}
		const double since = double(to.k) - ticks;
		if (since > drawn || double(read_at(piece)) > since + 1.0) {
			return false; // (not over the edge yet; or this lane was read since without it)
		}
		Move &m = s.move;
		m = Move();
		m.from = Spot{ piece, double(net_->prev_entry[pick]) };
		m.t0 = int64_t(std::floor(since));
		m.dt = double(to.k - m.t0);
		m.along = went;
		m.rate = speed;
		if (piece != last) {
			const Way &w = ways.between(piece, last);
			if (!w.found) {
				return false;
			}
			m.way = &w;
			m.along = m.from.place + w.sum - to.place;
		}
		s.plan = PLAN_DRAW;
		return true;
	}
	return false;
}

int64_t Store::read_after(const Lane &l, int64_t k) const {
	if (l.before == k) {
		return l.after;
	}
	for (const Reading &r : l.readings) {
		if (r.known && r.k > k) {
			return r.k;
		}
	}
	return NO_TICK;
}

bool Store::taken(int32_t piece, int64_t k, int64_t next, const Sight *to) const {
	for (uint32_t q = net_->next_at[size_t(piece)]; q < net_->next_at[size_t(piece) + 1]; ++q) {
		const int32_t on = net_->next[q];
		if (!covered(on)) {
			return false;
		}
		const double across = double(net_->next_entry[q]) / std::max(1, net_->speed[size_t(on)]); // (at the least)
		int64_t until = k; // it didn't come onto it up to then
		for (const Reading &r : lanes[size_t(cover_[size_t(on)] - 1)].readings) {
			if (!r.known || r.k <= k || until >= next) {
				continue;
			}
			if (double(r.k) - across > double(until)) {
				return false;
			}
			until = r.k;
		}
		if (until < next || (to != nullptr && to->k <= until)) {
			return false;
		}
	}
	return true;
}

double Store::measured(const Slot &s, int i) const {
	if (i < 1) {
		return 0.0;
	}
	const Sight &a = s.sights[i - 1], &b = s.sights[i];
	const Lane &la = lanes[size_t(a.lane)], &lb = lanes[size_t(b.lane)];
	const double dt = double(b.k - a.k);
	if (la.piece < 0 || lb.piece < 0 || dt <= 0.0 || dt > double(FAR_READINGS)) {
		return 0.0;
	}
	double al = a.place - b.place;
	if (a.lane != b.lane) {
		const Way &w = const_cast<Store *>(this)->ways.between(la.piece, lb.piece);
		al = w.found ? al + w.sum : 0.0;
	}
	return std::min(std::max(al / dt, 0.0), double(net_->speed[size_t(lb.piece)]));
}

// An item changes sides in a splitter from one tick to the next, up to a tile sideways, so a tick wrong shows. The two
// lanes' readings without it leave a few ticks open. In the game it waits at the input's front and comes on the tick the
// item before it on that output is a spacing past the start, right behind it; with none close before it, it never waited.
double Store::over(const Slot &s, int i, const Way &w, int depth, double &first) {
	const Sight &at = s.sights[i], &to = s.sights[i + 1];
	size_t q = 0;
	for (size_t j = 1; j < w.pieces.size(); ++j) {
		if (net_->splitter[size_t(w.pieces[j - 1])] == 1 && net_->splitter[size_t(w.pieces[j])] == 2) {
			if (q > 0) {
				return -1.0; // (two splitters: evenly)
			}
			q = j;
		}
	}
	if (q == 0) {
		return -1.0;
	}
	first = at.place;
	for (size_t j = 1; j < q; ++j) {
		first += w.entries[j];
	}
	const int32_t out = w.pieces[q];
	const double speed = std::max(1, net_->speed[size_t(out)]), dt = double(to.k - at.k);
	const double rest = std::max(0.0, double(at.place) + w.sum - to.place - first);
	double lo = first / speed, hi = dt - rest / speed;
	const Lane &from = lanes[size_t(at.lane)], &onto = lanes[size_t(to.lane)];
	if (q == 1) {
		const int64_t k = read_after(from, at.k); // (the input without it)
		hi = k != NO_TICK && k <= to.k ? std::min(hi, double(k - at.k) - 0.01) : hi;
	}
	const Reading *there = nullptr;
	if (onto.piece == out) {
		for (const Reading &r : onto.readings) {
			if (r.known && r.k > at.k && r.k < to.k) {
				lo = std::max(lo, double(r.k - at.k)); // (the output without it)
			}
			there = r.known && r.k == to.k ? &r : there;
		}
	}
	hi = std::min(std::max(hi, lo), dt - 0.01);
	lo = std::min(lo, hi);
	const Entry *before = nullptr; // the item before it on the output
	if (there != nullptr) {
		for (const Entry &x : there->items) {
			before = x.place < to.place && (before == nullptr || x.place > before->place) ? &x : before;
		}
	}
	if (before == nullptr || depth > 3 || hi - lo <= 0.5 || to.place - before->place >= SPACE + speed) {
		return hi;
	}
	const Slot &o = slots[size_t(before->slot)];
	int j = int(o.n) - 1;
	while (j >= 0 && o.sights[j].k != to.k) {
		--j;
	}
	if (j < 1 || to.k - o.sights[j - 1].k > 14 || lanes[size_t(o.sights[j - 1].lane)].piece < 0) {
		return hi;
	}
	const Sight &was = o.sights[j - 1];
	double t = 0.0; // when it had moved on a spacing
	if (was.lane == to.lane) {
		const double had = w.entries[q] - was.place, has = w.entries[q] - before->place;
		if (had >= SPACE) {
			t = double(was.k);
		} else { // (it moved on and stood in between, who knows which first: the middle of what that leaves open)
			const double x = std::max(double(was.k) + (SPACE - had) / speed, double(at.k) + lo);
			const double y = std::min(double(to.k) - (has - SPACE) / speed, double(at.k) + hi);
			t = x < y ? (x + y) / 2.0 : double(was.k) + double(to.k - was.k) * (SPACE - had) / std::max(1.0, has - had);
		}
	} else {
		const Way &ow = ways.between(lanes[size_t(was.lane)].piece, out);
		double unused = 0.0;
		const double c = ow.found ? over(o, j - 1, ow, depth + 1, unused) : -1.0;
		if (c < 0.0) {
			return hi;
		}
		t = double(was.k) + c + SPACE / speed;
	}
	return std::min(std::max(t - double(at.k), lo), hi);
}

void Store::plan(Slot &s) {
	int i = int(s.n) - 1;
	while (i >= 0 && double(s.sights[i].k) > drawn) {
		--i;
	}
	const Sight *to = i + 1 < int(s.n) ? &s.sights[i + 1] : nullptr;
	if (!s.kind_known) {
		s.plan = PLAN_NO_KIND;
		stats.no_kind += i >= 0 ? 1 : 0;
		return;
	}
	const Plan none = to != nullptr && double(to->k) - drawn <= double(e_) + 1.0 ? PLAN_SOON : PLAN_NONE;
	s.plan = none;
	if (none == PLAN_SOON) {
		s.now = Spot{ lanes[size_t(to->lane)].piece, double(to->place) };
	}
	if (i < 0 || drawn - double(s.sights[i].k) > double(FAR_READINGS)) {
		if (none == PLAN_SOON) {
			enter(s, *to);
		}
		return;
	}
	const Sight &at = s.sights[i];
	const Lane &lane = lanes[size_t(at.lane)];
	if (lane.piece < 0) {
		return;
	}
	const double speed = net_->speed[size_t(lane.piece)];
	Move &m = s.move;
	m = Move();
	m.from = Spot{ lane.piece, double(at.place) };
	m.t0 = at.k;
	const int64_t next = read_after(lane, at.k); // (the next reading of the lane it was on)
	if (!lane.covered && to != nullptr && to->k - at.k > e_) { // its lane left: v2's until it is read again
		if (none == PLAN_SOON) {
			enter(s, *to);
		}
		return;
	}
	if (to != nullptr && to->k - at.k <= FAR_READINGS && lanes[size_t(to->lane)].piece >= 0) {
		const double dt = double(to->k - at.k);
		// (missing from its own lane's reading between the two: it went on, or it was taken and put back)
		const bool lacked = next != NO_TICK && next < to->k;
		bool good = true;
		if (to->lane == at.lane) {
			m.along = at.place - to->place;
			good = !lacked;
		} else {
			const Way &w = ways.between(lane.piece, lanes[size_t(to->lane)].piece);
			if (w.found) {
				m.along = std::max(0.0, double(at.place) + w.sum - to->place);
				good = m.along <= double(w.speed) * dt * 1.35 + 64.0;
				// (over a lane that isn't read, only for a short while: it may have stood there)
				for (size_t q = 1; q + 1 < w.pieces.size() && dt > double(2 * e_); ++q) {
					good = good && covered(w.pieces[q]);
				}
				m.way = &w;
			} else {
				good = false;
				stats.no_way++;
			}
		}
		if (good) {
			m.dt = dt;
			m.rate = speed;
			const bool over = m.way != nullptr && m.way->splitter;
			m.ease = over || m.along <= 0.0 ? 0.0 : EASE; // (over a splitter evenly, or it changes sides too early)
			if (over) {
				m.knee = this->over(s, i, *m.way, 0, m.first);
			}
			bool moved_before = false, moves_after = false;
			if (i > 0) {
				const Sight &a = s.sights[i - 1];
				moved_before = at.k - a.k <= 2 * e_ && (a.lane != at.lane || a.place != at.place);
			}
			if (i + 2 < int(s.n)) {
				const Sight &b = s.sights[i + 2];
				moves_after = b.k - to->k <= 2 * e_ && (b.lane != to->lane || b.place != to->place);
			}
			m.early = moved_before || !moves_after;
			// (on a lane not read by now: v2's if v2 has it)
			s.plan = dt > double(e_) && !covered(spot(m, drawn).piece) ? PLAN_MAYBE : PLAN_DRAW;
			return;
		}
		m.way = nullptr;
		m.along = 0.0;
		if (!lacked) { // (it got there some other way: it stays until the later reading)
			s.plan = PLAN_DRAW;
			return;
		}
	}
	const double most = 2.0 * e_;
	if (next == NO_TICK) { // no reading since: on as it went; if its lane left, v2 has the whole row
		if (drawn - double(at.k) > most || lane.gone != INT64_MAX) {
			return;
		}
		// (read once, on its first ticks on the lane: it came at belt speed, as enter() had it)
		const bool came = i == 0 && double(net_->length[size_t(lane.piece)] - at.place) <= speed * double(e_);
		m.rate = came ? speed : measured(s, i);
		m.carry = most;
		s.carried = true;
		s.plan = PLAN_DRAW;
		return;
	}
	// its lane was read again without it: over the lane's end, or taken off the belt
	if (!leads_on(lane.piece) || double(at.place) > speed * double(next - at.k) + 8.0 || taken(lane.piece, at.k, next, to)) {
		if (drawn < double(next)) {
			m.rate = std::min(measured(s, i), double(at.place) / double(next - at.k));
			m.carry = double(next - at.k);
			s.plan = PLAN_DRAW;
		}
		return;
	}
	const double longest = most + e_; // (over `most` only while the lane it is on by now wasn't read since, a message lost)
	if (drawn > double(at.k) + longest) {
		return;
	}
	m.rate = speed;
	m.carry = longest;
	int32_t entry = -1;
	const Spot now = spot(m, drawn, &entry);
	const bool cov = covered(now.piece);
	if (cov && entry >= 0 && double(read_at(now.piece)) > drawn - (double(entry) - now.place) / std::max(1.0, speed) + 2.0) {
		return; // (nor on the lane it would be on by now)
	}
	if (!cov && drawn > double(at.k) + most) {
		return;
	}
	s.carried = drawn >= double(next);
	s.plan = cov && !s.carried ? PLAN_DRAW : PLAN_MAYBE;
}

Spot Store::spot(const Move &m, double t, int32_t *entry) const {
	double went = 0.0;
	const double on = t - double(m.t0);
	if (m.dt > 0.0 && m.knee >= 0.0) {
		went = on <= m.knee ? (m.knee > 0.0 ? std::min(m.first, m.first * on / m.knee) : m.first)
							: m.first + std::max(1.0e-6, (m.along - m.first) * (on - m.knee) / (m.dt - m.knee));
	} else if (m.dt > 0.0) {
		const double even = m.along * on / m.dt;
		went = even;
		if (m.ease > 0.0 && on >= 0.0) {
			const double eased = m.early ? std::min(m.along, m.rate * on) : std::max(0.0, m.along - m.rate * (m.dt - on));
			went = (1.0 - m.ease) * even + m.ease * eased;
		}
	} else {
		went = m.rate * std::min(on, m.carry);
	}
	Spot s = m.from;
	s.place -= went;
	if (entry != nullptr) {
		*entry = -1;
	}
	if (m.way != nullptr) {
		for (size_t q = 1; q < m.way->pieces.size() && s.place < 0.0; ++q) {
			s.piece = m.way->pieces[q];
			s.place += m.way->entries[q];
		}
		return s;
	}
	for (int step = 0; step < WAY_LANES && s.place < 0.0 && leads_on(s.piece); ++step) {
		const uint32_t i = net_->next_at[size_t(s.piece)];
		s.place += net_->next_entry[i];
		s.piece = net_->next[i];
		if (entry != nullptr) {
			*entry = net_->next_entry[i];
		}
	}
	s.place = std::max(s.place, 0.0);
	return s;
}

Spot Store::drawn_at(const Trail &own, const Spot &now) const {
	const double left = 1.0 - (drawn - own.slide_from) / SLIDE_TICKS;
	return !fresh(own) || own.slide == 0.0 || left <= 0.0 || now.piece < 0 ? now : ways.shift(now, own.slide * left, net_->find(own.key));
}

Store::Shift Store::follow(Trail &own, const Trail *from, const Spot &now, const Spot &then, Ways &w) const {
	Shift out;
	out.at = now;
	const bool went_on = fresh(own);
	int32_t last = net_ != nullptr && went_on ? net_->find(own.key) : -1;
	if (!went_on) {
		own.slide = 0.0; // (not drawn the frame before: nothing to go on from)
	}
	if (from != nullptr && fresh(*from)) {
		double off = 0.0;
		own.slide = 0.0;
		const Spot was = where(*from);
		last = was.piece;
		if (last >= 0 && now.piece >= 0 && w.distance(was, then, off)) {
			const double far = std::fabs(off);
			out.offset = far;
			out.swap = far > 256.0 ? 3 : far > 64.0 ? 2 : 1;
			if (far <= 256.0) {
				own.slide = off;
				own.slide_from = drawn_before;
			}
		} else {
			out.swap = 4;
		}
	}
	if (own.slide != 0.0) {
		const double left = 1.0 - (drawn - own.slide_from) / SLIDE_TICKS;
		if (left <= 0.0) {
			own.slide = 0.0;
		} else if (now.piece >= 0) {
			out.at = w.shift(now, own.slide * left, last);
			out.moved = true;
		}
	}
	own.frame = frame;
	own.key = out.at.piece >= 0 ? net_->key[size_t(out.at.piece)] : -1;
	own.place = out.at.place;
	return out;
}

void Store::count(const Shift &s) {
	if (s.swap == 0) {
		return;
	}
	stats.swaps++;
	stats.no_way += s.swap == 4 ? 1 : 0;
	stats.over_quarter += s.swap == 2 || s.swap == 3 ? 1 : 0;
	stats.over_tile += s.swap == 3 ? 1 : 0;
	if (s.swap < 3) {
		stats.offset_max = std::max(stats.offset_max, s.offset);
	}
}

} // namespace beltlive
