// SPDX-License-Identifier: GPL-3.0-or-later
// BeltAsksNative: see belt_asks_native.h.

#include "belt_asks_native.h"

#include "belt_lane_router_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

// The lanes' table: the router's own, else (a test's) whatever answers has_v2 and lane_point.
struct Lanes {
	Object *any;
	const BeltLaneRouterNative *router;

	explicit Lanes(Object *lanes) :
			any(lanes), router(Object::cast_to<BeltLaneRouterNative>(lanes)) {}
	bool has(int64_t key) const {
		return router != nullptr ? router->has_v2(key) : any != nullptr && bool(any->call("has_v2", key));
	}
	Vector2 start(int64_t key) const {
		return router != nullptr ? router->lane_point(key, 0.0) : Vector2(any->call("lane_point", key, 0.0));
	}
};

PackedInt64Array numbers(const Dictionary &msg, const char *name) {
	const Variant v = msg.get(name, Variant());
	if (v.get_type() == Variant::PACKED_INT64_ARRAY) {
		return v;
	}
	return v.get_type() == Variant::ARRAY ? PackedInt64Array(Array(v)) : PackedInt64Array();
}

PackedInt64Array packed(const std::vector<int64_t> &from) {
	PackedInt64Array out;
	out.resize(int64_t(from.size()));
	std::copy(from.begin(), from.end(), out.ptrw());
	return out;
}

// Ticks after which an ask without an answer is repeated.
int64_t patience(int64_t attempts) {
	return std::min<int64_t>(120, int64_t(30) << std::clamp<int64_t>(attempts - 1, 0, 2));
}

Dictionary entry_of(int64_t sent, int64_t attempts, int64_t level, int64_t topo) {
	Dictionary e;
	e["sent"] = sent;
	e["attempts"] = attempts;
	e["level"] = level;
	e["topo"] = topo;
	return e;
}

} // namespace

void BeltAsksNative::_bind_methods() {
	ClassDB::bind_static_method("BeltAsksNative", D_METHOD("wire_asks", "flat", "leveled", "lanes", "view", "most"), &BeltAsksNative::wire_asks);
	ClassDB::bind_static_method("BeltAsksNative", D_METHOD("clear_inflight", "parts", "inflight", "escalate"), &BeltAsksNative::clear_inflight);
	ClassDB::bind_static_method("BeltAsksNative", D_METHOD("collect", "inflight", "lanes", "legacy", "legacy_level", "due", "leveled", "plain", "known", "now", "topo", "escalate", "most_attempts"), &BeltAsksNative::collect);
}

PackedInt64Array BeltAsksNative::wire_asks(const PackedInt64Array &flat, bool leveled, Object *lanes, const Rect2 &view, int64_t most) {
	const Lanes table(lanes);
	const int64_t step = leveled ? 2 : 1;
	const int64_t *in = flat.ptr();
	const bool looks = view.has_area();
	std::vector<int64_t> out;
	std::unordered_set<int64_t> seen;
	for (int64_t i = flat.size() - step; i >= 0; i -= step) {
		const int64_t key = in[i];
		if (!seen.insert(key).second) {
			continue;
		}
		if (looks && !(table.has(key) && view.has_point(table.start(key)))) {
			continue;
		}
		out.push_back(key);
		if (leveled) {
			out.push_back(in[i + 1]);
		}
		if (int64_t(out.size()) >= most * step) {
			break;
		}
	}
	return packed(out);
}

void BeltAsksNative::clear_inflight(const Array &parts, Dictionary inflight, bool escalate) {
	const auto read = [&](int64_t key, int64_t tick) {
		if (inflight.has(key) && tick >= int64_t(Dictionary(inflight[key])["sent"])) {
			inflight.erase(key);
		}
	};
	// A bare count for a lane asked at level 3 or less: with `escalate` noted, for the next round to ask for more.
	const auto counted = [&](int64_t key, int64_t tick) {
		Dictionary e = inflight[key];
		if (int64_t(e["level"]) > 3) {
			return;
		}
		if (escalate) {
			if (tick > int64_t(e["sent"])) {
				e["pc_replied"] = true;
				e["pc_tick"] = tick;
			}
		} else if (tick >= int64_t(e["sent"])) {
			inflight.erase(key);
		}
	};
	for (int64_t p = 0; p < parts.size() && !inflight.is_empty(); ++p) {
		const Dictionary msg = parts[p];
		const PackedInt64Array sl = numbers(msg, "sl");
		const int64_t *a = sl.ptr();
		for (int64_t i = 0, n = sl.size(); i + 2 < n;) {
			const int64_t count = a[i + 2];
			if (count < 0 || count > (n - i - 3) / 4) { // (as a division: a made-up count can't overflow)
				break;
			}
			read(a[i], a[i + 1]);
			i += 3 + count * 4;
		}
		const PackedInt64Array gr = numbers(msg, "gr");
		a = gr.ptr();
		for (int64_t i = 0, n = gr.size(); i + 5 < n;) {
			const int64_t count = a[i + 5];
			if (count < 0 || count > (n - i - 6) / 4) {
				break;
			}
			read(a[i + 4], a[i + 1]);
			i += 6 + count * 4;
		}
		std::unordered_map<int64_t, int64_t> ticks; // of the lanes asked for: the newest count's
		const PackedInt64Array pc = numbers(msg, "pc");
		a = pc.ptr();
		for (int64_t i = 0; i + 4 < pc.size(); i += 5) {
			if (inflight.has(a[i])) {
				int64_t &t = ticks.try_emplace(a[i], -1).first->second;
				t = std::max(t, a[i + 1]);
				counted(a[i], a[i + 1]);
			}
		}
		const PackedInt64Array pu = numbers(msg, "pu");
		a = pu.ptr();
		for (int64_t i = 0; i + 2 < pu.size(); i += 3) {
			if (inflight.has(a[i])) {
				const auto t = ticks.find(a[i]);
				counted(a[i], t == ticks.end() ? -1 : t->second);
			}
		}
		const PackedInt64Array dl = numbers(msg, "dl");
		a = dl.ptr();
		for (int64_t i = 0; i < dl.size(); ++i) {
			inflight.erase(a[i]);
		}
	}
}

Array BeltAsksNative::collect(Dictionary inflight, Object *lanes, const PackedInt64Array &legacy, int64_t legacy_level,
		const PackedInt64Array &due, const PackedInt64Array &leveled, const PackedInt64Array &plain, bool known,
		int64_t now, int64_t topo, bool escalate, int64_t most_attempts) {
	const Lanes table(lanes);
	std::vector<int64_t> order;
	std::unordered_map<int64_t, int64_t> wanted; // lane -> level
	const auto want = [&](int64_t key, int64_t level, bool looked) {
		if (key <= 0) {
			return;
		}
		level = std::clamp<int64_t>(level, 1, 5);
		const auto it = wanted.find(key);
		if (it != wanted.end()) {
			it->second = std::max(it->second, level);
		} else if (looked || table.has(key)) {
			wanted.emplace(key, level);
			order.push_back(key);
		}
	};
	for (int64_t i = 0; i < legacy.size(); ++i) {
		want(legacy[i], legacy_level, false);
	}
	for (int64_t i = 0; i < due.size(); ++i) {
		want(due[i], 5, true);
	}
	for (int64_t i = 0; i + 1 < leveled.size(); i += 2) {
		want(leveled[i], leveled[i + 1], known);
	}
	for (int64_t i = 0; i < plain.size(); ++i) {
		want(plain[i], 5, known);
	}

	struct Asked {
		int64_t sent, attempts, level;
		bool replied;
	};
	std::unordered_map<int64_t, Asked> book; // those of this topo that stay
	const Variant k_sent("sent"), k_attempts("attempts"), k_level("level"), k_topo("topo"), k_replied("pc_replied");
	const Array keys = inflight.keys();
	const Array entries = inflight.values();
	book.reserve(size_t(keys.size()) * 2);
	for (int64_t i = 0; i < keys.size(); ++i) {
		const int64_t key = keys[i];
		const Dictionary e = entries[i];
		if (int64_t(e[k_topo]) != topo || !(wanted.count(key) != 0 || table.has(key))) {
			inflight.erase(key);
			continue;
		}
		const Asked a = { int64_t(e[k_sent]), int64_t(e[k_attempts]), int64_t(e[k_level]), bool(e.get(k_replied, false)) };
		if (now - a.sent >= patience(a.attempts)) {
			if (a.attempts < most_attempts) {
				want(key, 5, true);
			} else if (wanted.count(key) == 0) {
				inflight.erase(key);
				continue;
			}
		}
		book.emplace(key, a);
	}

	std::vector<int64_t> out_keys, out_levels;
	const auto ask = [&](int64_t key, int64_t attempts, int64_t level) {
		inflight[key] = entry_of(now, attempts, level, topo);
		out_keys.push_back(key);
		out_levels.push_back(level);
	};
	for (const int64_t key : order) {
		const int64_t level = wanted[key];
		const auto it = book.find(key);
		if (it == book.end()) {
			ask(key, 1, level);
			continue;
		}
		const Asked &a = it->second;
		const bool replied = escalate && a.replied;
		if (level > a.level || replied) {
			const int64_t least = std::max<int64_t>(1, a.attempts);
			ask(key, replied ? least + 1 : (escalate ? least : 1), replied ? 5 : level);
		} else if (now - a.sent >= patience(a.attempts)) {
			const int64_t next = a.attempts + 1;
			ask(key, next, next >= 2 ? 5 : std::clamp<int64_t>(std::max(a.level, level), 1, 5));
		}
	}
	return Array::make(packed(out_keys), packed(out_levels));
}
