// The live playback's messages: see belt_playback_live_native.h. GPL-3.0 like the rest of Zenith.

#include "belt_playback_live_native.h"

#include <algorithm>
#include <cmath>
#include <iterator>
#include <utility>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>

using namespace godot;

namespace {

int64_t to_int(const Variant &v) {
	if (v.get_type() == Variant::INT) {
		return int64_t(v);
	}
	if (v.get_type() == Variant::FLOAT) {
		const double d = double(v);
		return std::isfinite(d) ? int64_t(d) : 0;
	}
	return 0;
}

// The binary reader's packed numbers, or JSON's list of them.
std::vector<int64_t> numbers(const Variant &v) {
	std::vector<int64_t> out;
	if (v.get_type() == Variant::PACKED_INT64_ARRAY) {
		const PackedInt64Array a = v;
		out.assign(a.ptr(), a.ptr() + a.size());
	} else if (v.get_type() == Variant::ARRAY) {
		const Array a = v;
		out.reserve(size_t(a.size()));
		for (int64_t i = 0; i < a.size(); ++i) {
			out.push_back(to_int(a[i]));
		}
	}
	return out;
}

void add(Dictionary &stats, const char *key, int64_t n) {
	stats[key] = to_int(stats.get(key, 0)) + n;
}

int64_t apart(int64_t a, int64_t b) {
	return a > b ? a - b : b - a;
}

// f(lane, items) for each lane a message lists.
template <typename F>
void each_lane(const std::vector<int64_t> &l, F f) {
	for (size_t i = 0; i + 1 < l.size();) {
		const int64_t n = std::max<int64_t>(0, l[i + 1]);
		f(l[i]);
		if (n > int64_t(l.size())) {
			return;
		}
		i += 2 + 2 * size_t(n);
	}
}

} // namespace

void BeltPlaybackLive::take(const Dictionary &msg, Dictionary stats) {
	add(stats, "pb_msgs", 1);
	beltlive::Msg m;
	m.k = to_int(msg.get("k", 0));
	const int64_t k = m.k;
	if (to_int(msg.get("on", 0)) != 1) {
		if (next_ >= 0 && k < first_ && first_ - k <= RESTART) {
			add(stats, "pb_late", 1);
			return;
		}
		stop_ = k;
		lane_k_.clear();
		if (next_ >= 0) {
			add(stats, "pb_stops", 1);
			judge(newest_, stats);
		}
		next_ = -1;
		left_.clear();
		m.forget = 1;
		live_->inbox.put(std::move(m));
		return;
	}
	if (stop_ >= 0 && k <= stop_ && stop_ - k <= RESTART) {
		add(stats, "pb_late", 1);
		return;
	}
	stop_ = apart(k, stop_) > RESTART ? -1 : stop_;
	m.lanes = numbers(msg.get("l", Variant()));
	int64_t lanes = 0;
	each_lane(m.lanes, [&](int64_t) { lanes++; });
	add(stats, "pb_lanes", lanes);
	if (next_ < 0 || apart(k, newest_) > RESTART) {
		m.forget = next_ < 0 ? 1 : 2;
		next_ = newest_ = first_ = k;
		left_.clear();
		lane_k_.clear();
	}
	if (k < next_) {
		add(stats, "pb_late", 1);
		return;
	}
	m.e = int32_t(std::min<int64_t>(std::max<int64_t>(1, to_int(msg.get("e", 0))), 600));
	m.part = int32_t(to_int(msg.get("part", 1)));
	m.parts = int32_t(std::max<int64_t>(1, to_int(msg.get("parts", 1))));
	m.kinds = numbers(msg.get("n", Variant()));
	m.gone = numbers(msg.get("d", Variant()));
	m.reading = true;
	auto left = left_.emplace(k, m.parts).first;
	left->second--;
	newest_ = std::max(newest_, k);
	if (note_lanes(m, stats)) {
		m.forget = std::max<uint8_t>(m.forget, 1);
	}
	judge(newest_ - WINDOW, stats);
	live_->inbox.put(std::move(m));
	if (apart(k, told_) >= STATS_EVERY) {
		told_ = k;
		stats.merge(drawn_stats(), true);
	}
}

// A lane is listed on ticks with one `k % e` as long as it stays. On another one, the bridge started anew and its stop
// was missed: nothing known holds any more (true).
bool BeltPlaybackLive::note_lanes(const beltlive::Msg &m, Dictionary &stats) {
	const int64_t e = m.e, k = m.k, keep = FORGET_READINGS * e;
	bool forget = e != e_ && !lane_k_.empty();
	e_ = e;
	for (int64_t lane : m.gone) {
		lane_k_.erase(lane);
	}
	each_lane(m.lanes, [&](int64_t lane) {
		auto it = lane_k_.find(lane);
		if (it != lane_k_.end() && (k - it->second) % e != 0 && apart(k, it->second) <= keep) {
			forget = true;
		}
	});
	if (forget) {
		add(stats, "pb_forgot", 1);
		lane_k_.clear();
	}
	each_lane(m.lanes, [&](int64_t lane) {
		auto it = lane_k_.emplace(lane, k).first;
		it->second = std::max(it->second, k);
	});
	if (apart(k, dropped_) >= DROP_EVERY) {
		dropped_ = k;
		for (auto it = lane_k_.begin(); it != lane_k_.end();) {
			it = k - it->second > keep ? lane_k_.erase(it) : std::next(it);
		}
	}
	return forget;
}

// Ticks up to `last` judged.
void BeltPlaybackLive::judge(int64_t last, Dictionary &stats) {
	int64_t ticks = 0, missing = 0;
	for (; next_ <= last; ++next_) {
		auto it = left_.find(next_);
		ticks++;
		missing += it == left_.end() || it->second != 0 ? 1 : 0;
		if (it != left_.end()) {
			left_.erase(it);
		}
	}
	if (ticks > 0) {
		add(stats, "pb_ticks", ticks);
	}
	if (missing > 0) {
		add(stats, "pb_missing", missing);
	}
}

Dictionary BeltPlaybackLive::drawn_stats() const {
	beltlive::Stats s;
	{
		std::lock_guard<std::mutex> lk(live_->stats_mx);
		s = live_->stats;
	}
	Dictionary d;
	d["pb_frames"] = s.frames;
	d["pb_drawn"] = s.drawn;
	d["pb_drawn_v2"] = s.drawn_v2;
	d["pb_swaps"] = s.swaps;
	d["pb_offset_max"] = s.offset_max / 256.0;
	d["pb_over_quarter"] = s.over_quarter;
	d["pb_over_tile"] = s.over_tile;
	d["pb_no_kind"] = s.no_kind;
	d["pb_carried"] = s.carried;
	d["pb_edge_v2"] = s.edge_v2;
	d["pb_no_way"] = s.no_way;
	d["pb_lanes_known"] = s.lanes;
	d["pb_lanes_covered"] = s.covered;
	d["pb_items"] = s.items;
	d["pb_us_median"] = s.us_median;
	d["pb_us_p99"] = s.us_p99;
	d["pb_us_max"] = s.us_max;
	d["pb_us_own"] = s.us_live_median;
	return d;
}

void BeltPlaybackLive::_bind_methods() {
	ClassDB::bind_method(D_METHOD("take", "msg", "stats"), &BeltPlaybackLive::take);
	ClassDB::bind_method(D_METHOD("drawn_stats"), &BeltPlaybackLive::drawn_stats);
}
