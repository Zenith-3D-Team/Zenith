// SPDX-License-Identifier: GPL-3.0-or-later
#include "bridge_queue_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

static int64_t variant_to_int_or(const Variant &v, int64_t def) {
	Variant::Type t = v.get_type();
	if (t == Variant::INT) {
		return (int64_t)v;
	}
	if (t == Variant::FLOAT) {
		double d = (double)v;
		if (std::isfinite(d) && std::abs(d) < 9.0e18) {
			return (int64_t)d;
		}
	}
	return def;
}

static bool extract_type_str(const Dictionary &msg, char *buf, int cap, int &out_len) {
	Variant tv = msg.get("t", Variant());
	Variant::Type vt = tv.get_type();
	String s;
	if (vt == Variant::STRING) {
		s = tv;
	} else if (vt == Variant::STRING_NAME) {
		s = String(tv);
	} else {
		out_len = 0;
		return false;
	}
	int64_t slen = s.length();
	if (slen <= 0 || slen >= cap) {
		out_len = 0;
		return false;
	}
	for (int64_t i = 0; i < slen; i++) {
		char32_t ch = s[(int)i];
		if (ch >= 0x80) {
			out_len = 0;
			return false;
		}
		buf[i] = (char)ch;
	}
	buf[slen] = '\0';
	out_len = (int)slen;
	return true;
}

static inline bool eq2(const char *s, int len, const char *lit) {
	return len == 2 && s[0] == lit[0] && s[1] == lit[1];
}

static inline bool eq3(const char *s, int len, const char *lit) {
	return len == 3 && s[0] == lit[0] && s[1] == lit[1] && s[2] == lit[2];
}

static int single_snap_id(const char *t, int len) {
	if (eq2(t, len, "cq")) {
		return 0;
	}
	if (eq2(t, len, "al")) {
		return 1;
	}
	if (eq3(t, len, "sky")) {
		return 2;
	}
	return -1;
}

static int multi_snap_id(const char *t, int len) {
	if (len != 2) {
		return -1;
	}
	if (t[0] == 'm' && t[1] == 'v') {
		return 0;
	}
	if (t[0] == 'i' && t[1] == 'h') {
		return 1;
	}
	if (t[0] == 'g' && t[1] == 'i') {
		return 2;
	}
	if (t[0] == 'e' && t[1] == 'n') {
		return 3;
	}
	if (t[0] == 'h' && t[1] == 'p') {
		return 4;
	}
	return -1;
}

static bool is_prio_barrier(const char *t, int len) {
	if (len == 5 && std::memcmp(t, "ready", 5) == 0) {
		return true;
	}
	if (len == 7 && (std::memcmp(t, "welcome", 7) == 0 || std::memcmp(t, "surface", 7) == 0)) {
		return true;
	}
	return false;
}

static int classify_dict(const Dictionary &d, bool ef_belt_lane) {
	int flags = BridgeQueueNative::FLAG_IS_DICT;
	bool has_r = d.has("r");
	if (has_r) {
		flags |= BridgeQueueNative::FLAG_HAS_R;
	}
	char t[16];
	int len = 0;
	if (!extract_type_str(d, t, (int)sizeof(t), len)) {
		return flags;
	}

	int lane = BridgeQueueNative::LANE_BULK;
	bool is_single_snap = false;
	bool is_multi_snap = false;

	switch (len) {
		case 2:
			if (t[0] == 'm' && t[1] == 'e') {
				lane = BridgeQueueNative::LANE_ME;
			} else if (t[0] == 'c' && t[1] == 'q') {
				lane = BridgeQueueNative::LANE_PRIO;
				is_single_snap = true;
			} else if (t[0] == 'a' && t[1] == 'l') {
				is_single_snap = true;
			} else if (t[0] == 'm' && t[1] == 'v') {
				lane = BridgeQueueNative::LANE_LIVE;
				is_multi_snap = true;
			} else if (t[0] == 'h' && t[1] == 'p') {
				lane = BridgeQueueNative::LANE_LIVE;
				is_multi_snap = true;
			} else if (t[0] == 'i' && t[1] == 'e') {
				lane = BridgeQueueNative::LANE_LIVE;
				flags |= BridgeQueueNative::FLAG_IS_IE;
			} else if (t[0] == 'r' && t[1] == 'b') {
				lane = BridgeQueueNative::LANE_LIVE;
			} else if (t[0] == 'p' && t[1] == 'j') {
				lane = BridgeQueueNative::LANE_LIVE;
			} else if (t[0] == 'b' && t[1] == 's') {
				lane = BridgeQueueNative::LANE_BELT;
			} else if (t[0] == 'i' && t[1] == 'h') {
				is_multi_snap = true;
			} else if (t[0] == 'g' && t[1] == 'i') {
				is_multi_snap = true;
			} else if (t[0] == 'e' && t[1] == 'n') {
				is_multi_snap = true;
			} else if (t[0] == 'q' && t[1] == 'b') {
				lane = BridgeQueueNative::LANE_PRIO;
			} else if (t[0] == 'e' && t[1] == 'q') {
				lane = BridgeQueueNative::LANE_PRIO;
			} else if (ef_belt_lane && t[0] == 'e' && t[1] == 'f') {
				lane = BridgeQueueNative::LANE_BELT;
			} else if (t[0] == 'd' && t[1] == 'g') {
				flags |= BridgeQueueNative::FLAG_IS_DG;
			}
			break;
		case 3:
			if (std::memcmp(t, "sky", 3) == 0) {
				is_single_snap = true;
			} else if (std::memcmp(t, "add", 3) == 0 || std::memcmp(t, "upd", 3) == 0) {
				lane = BridgeQueueNative::LANE_CHUNK_DELTA;
			} else if (std::memcmp(t, "del", 3) == 0) {
				lane = BridgeQueueNative::LANE_CHUNK_DELTA;
				flags |= BridgeQueueNative::FLAG_IS_DEL;
			} else if (std::memcmp(t, "afx", 3) == 0) {
				lane = BridgeQueueNative::LANE_LIVE;
			} else if (std::memcmp(t, "lod", 3) == 0) {
				lane = BridgeQueueNative::LANE_LOD;
			} else if (std::memcmp(t, "hsw", 3) == 0) {
				lane = BridgeQueueNative::LANE_BELT;
			} else if (std::memcmp(t, "gui", 3) == 0 || std::memcmp(t, "inv", 3) == 0 ||
					std::memcmp(t, "mnd", 3) == 0 || std::memcmp(t, "pku", 3) == 0 ||
					std::memcmp(t, "msg", 3) == 0 || std::memcmp(t, "won", 3) == 0) {
				lane = BridgeQueueNative::LANE_PRIO;
			}
			break;
		case 4:
			if (std::memcmp(t, "ents", 4) == 0) {
				flags |= BridgeQueueNative::FLAG_CHUNK_OR_ENTS;
			} else if (std::memcmp(t, "shot", 4) == 0 || std::memcmp(t, "guns", 4) == 0 ||
					std::memcmp(t, "clip", 4) == 0 || std::memcmp(t, "hist", 4) == 0 ||
					std::memcmp(t, "cmdr", 4) == 0 || std::memcmp(t, "spks", 4) == 0) {
				lane = BridgeQueueNative::LANE_PRIO;
			}
			break;
		case 5:
			if (std::memcmp(t, "ready", 5) == 0) {
				flags |= BridgeQueueNative::FLAG_PRIO_BARRIER | BridgeQueueNative::FLAG_IS_READY;
			} else if (std::memcmp(t, "chunk", 5) == 0) {
				flags |= BridgeQueueNative::FLAG_CHUNK_OR_ENTS;
			} else if (std::memcmp(t, "slots", 5) == 0 || std::memcmp(t, "bp_ok", 5) == 0) {
				lane = BridgeQueueNative::LANE_PRIO;
			}
			break;
		case 7:
			if (std::memcmp(t, "welcome", 7) == 0) {
				flags |= BridgeQueueNative::FLAG_PRIO_BARRIER | BridgeQueueNative::FLAG_BELT_BARRIER |
						BridgeQueueNative::FLAG_IS_WELCOME;
			} else if (std::memcmp(t, "surface", 7) == 0) {
				flags |= BridgeQueueNative::FLAG_PRIO_BARRIER | BridgeQueueNative::FLAG_BELT_BARRIER;
			}
			break;
		case 9:
			if (std::memcmp(t, "craftable", 9) == 0) {
				lane = BridgeQueueNative::LANE_PRIO;
			}
			break;
		default:
			break;
	}

	int wk = BridgeQueueNative::WK_PLAIN;
	if (flags & BridgeQueueNative::FLAG_PRIO_BARRIER) {
		wk = BridgeQueueNative::WK_BARRIER;
	} else if (!has_r && (is_single_snap || is_multi_snap)) {
		wk = BridgeQueueNative::WK_SNAPSHOT;
	}
	return flags | wk | (lane << BridgeQueueNative::LANE_SHIFT);
}

struct MultiTickEntry {
	int64_t parts = 1;
	uint64_t mask = 0;
	int64_t seen_count = 0;
	std::vector<int64_t> extra;

	void add_part(int64_t part) {
		if (part >= 0 && part < 64) {
			uint64_t bit = (uint64_t)1 << part;
			if ((mask & bit) == 0) {
				mask |= bit;
				seen_count++;
			}
			return;
		}
		if (std::find(extra.begin(), extra.end(), part) == extra.end()) {
			extra.push_back(part);
			seen_count++;
		}
	}
};

struct CoalesceCandidate {
	int32_t idx;
	int8_t type_id;
	bool is_multi;
	int64_t k;
};

static const std::unordered_set<std::string> &priority_command_set() {
	static const std::unordered_set<std::string> kSet = {
		"walk", "drive", "enter", "mine", "mine_stop", "mine_at",
		"build", "blueprint", "rails", "tile", "tile_mine", "rotate", "flip",
		"open", "close", "pick", "take", "put", "move", "xfer", "fast",
		"sort", "inv_filter", "drop", "pickup", "pickup_stop",
		"shoot", "gun", "throw", "craft", "cancel_craft",
		"wire", "wire_clear", "decon", "upgrade",
		"copy", "paste", "paste_settings", "undo", "redo",
		"qb_set", "qb_sel", "qb_page",
		"set_recipe", "set_bar", "set_inserter", "set_splitter", "set_switch",
		"set_loader", "set_editor_entity",
		"set_panel", "set_cb", "set_cc", "set_color", "set_lamp",
		"set_desc", "set_speaker", "set_pump", "set_targets", "set_vehicle",
		"set_artillery", "set_requests", "set_storage_filter", "set_chest_logistics",
		"set_char_requests", "set_section", "set_schedule", "set_char_color",
		"set_lnet_name", "lnet_find",
		"train_go", "train_mode", "train_mode_id", "train_temp", "train_add_stop", "train_station",
		"set_stop", "set_interrupts", "rename_interrupt", "set_train_group",
		"eq_put", "eq_take", "eq_move", "eq_toggle",
		"repair", "pause", "focus", "sub", "bre", "nack",
		"modreq", "unghost", "respawn", "flush", "spider_go",
		"set_hub", "set_pad", "set_silo", "silo_launch", "set_collector",
		"ride", "land", "plat_new", "plat_board", "plat_pause", "plat_del", "plat_name",
		"view", "research", "research_cancel", "research_move", "bp_page", "bp_del", "bp_set",
		"tag_add", "tag_del", "mpress", "mset",
		"filter_copy", "filter_paste",
		"toggle_entity"
	};
	return kSet;
}

} // namespace

Dictionary BridgeQueueNative::coalesce_skips(const Array &queue, int from_idx, bool stop_at_barrier,
		const PackedByteArray &waiting_kind) const {
	Dictionary skips;
	int64_t start = std::max<int64_t>(0, (int64_t)from_idx);
	int64_t qsize = (int64_t)queue.size();
	if (qsize - start <= 1) {
		return skips;
	}
	bool by_kind = ((int64_t)waiting_kind.size() == qsize);
	const uint8_t *kp = by_kind ? waiting_kind.ptr() : nullptr;

	int64_t single_last[3] = { -1, -1, -1 };
	std::unordered_map<int64_t, MultiTickEntry> multi_ticks[5];
	std::vector<CoalesceCandidate> candidates;
	candidates.reserve(64);

	char t[16];
	for (int64_t i = start; i < qsize; i++) {
		if (by_kind) {
			uint8_t kd = kp[i];
			if (kd == WK_PLAIN) {
				continue;
			}
			if (kd == WK_BARRIER) {
				if (stop_at_barrier) {
					break;
				}
				continue;
			}
		}
		const Variant &item = queue[(int)i];
		if (item.get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary msg = item;
		int tlen = 0;
		bool got_t = extract_type_str(msg, t, (int)sizeof(t), tlen);
		if (stop_at_barrier && got_t && is_prio_barrier(t, tlen)) {
			break;
		}
		if (msg.has("r") || !got_t) {
			continue;
		}
		int sid = single_snap_id(t, tlen);
		if (sid >= 0) {
			single_last[sid] = i;
			candidates.push_back({ (int32_t)i, (int8_t)sid, false, -1 });
			continue;
		}
		int mid = multi_snap_id(t, tlen);
		if (mid >= 0) {
			int64_t k = variant_to_int_or(msg.get("k", Variant()), -1);
			if (k < 0) {
				continue;
			}
			int64_t part = variant_to_int_or(msg.get("part", Variant()), 1);
			int64_t parts = std::max<int64_t>(1, variant_to_int_or(msg.get("parts", Variant()), 1));
			MultiTickEntry &entry = multi_ticks[mid][k];
			if (parts > entry.parts) {
				entry.parts = parts;
			}
			entry.add_part(part);
			candidates.push_back({ (int32_t)i, (int8_t)mid, true, k });
		}
	}

	if (candidates.empty()) {
		return skips;
	}

	int64_t multi_best[5] = { -1, -1, -1, -1, -1 };
	bool any_best = (single_last[0] >= 0 || single_last[1] >= 0 || single_last[2] >= 0);
	for (int m = 0; m < 5; m++) {
		int64_t best_k = -1;
		for (const auto &kv : multi_ticks[m]) {
			const MultiTickEntry &entry = kv.second;
			if (entry.parts <= 1 || entry.seen_count >= entry.parts) {
				if (kv.first > best_k) {
					best_k = kv.first;
				}
			}
		}
		multi_best[m] = best_k;
		if (best_k >= 0) {
			any_best = true;
		}
	}

	if (!any_best) {
		return skips;
	}

	for (const CoalesceCandidate &c : candidates) {
		if (!c.is_multi) {
			if ((int64_t)c.idx < single_last[c.type_id]) {
				skips[(int64_t)c.idx] = true;
			}
		} else {
			int64_t best = multi_best[c.type_id];
			if (best >= 0 && c.k >= 0 && c.k < best) {
				skips[(int64_t)c.idx] = true;
			}
		}
	}
	return skips;
}

int BridgeQueueNative::classify_message(const Variant &msg) const {
	if (msg.get_type() != Variant::DICTIONARY) {
		return 0;
	}
	return classify_dict((Dictionary)msg, ef_belt_lane_);
}

PackedInt32Array BridgeQueueNative::classify_batch(const Array &msgs) const {
	int64_t n = (int64_t)msgs.size();
	PackedInt32Array out;
	out.resize((int)n);
	int32_t *wp = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const Variant &v = msgs[(int)i];
		wp[i] = (v.get_type() == Variant::DICTIONARY) ? (int32_t)classify_dict((Dictionary)v, ef_belt_lane_) : 0;
	}
	return out;
}

int BridgeQueueNative::waiting_kind(const Variant &msg) const {
	return classify_message(msg) & WK_MASK;
}

Variant BridgeQueueNative::delta_chunk(const Dictionary &msg) const {
	char t[16];
	int len = 0;
	if (extract_type_str(msg, t, (int)sizeof(t), len) && eq3(t, len, "del")) {
		if (msg.has("x") && msg.has("y")) {
			int64_t x = variant_to_int_or(msg["x"], 0);
			int64_t y = variant_to_int_or(msg["y"], 0);
			return Vector2i((int32_t)std::floor((double)x / 256.0 / 32.0),
					(int32_t)std::floor((double)y / 256.0 / 32.0));
		}
		return Variant();
	}
	Variant e = msg.get("e", Variant());
	Variant::Type et = e.get_type();
	if (et == Variant::ARRAY) {
		Array arr = e;
		if (arr.size() >= 4) {
			int64_t x = variant_to_int_or(arr[2], 0);
			int64_t y = variant_to_int_or(arr[3], 0);
			return Vector2i((int32_t)std::floor((double)x / 256.0 / 32.0),
					(int32_t)std::floor((double)y / 256.0 / 32.0));
		}
	} else if (et == Variant::PACKED_INT32_ARRAY) {
		PackedInt32Array arr = e;
		if (arr.size() >= 4) {
			return Vector2i((int32_t)std::floor((double)arr[2] / 256.0 / 32.0),
					(int32_t)std::floor((double)arr[3] / 256.0 / 32.0));
		}
	} else if (et == Variant::PACKED_INT64_ARRAY) {
		PackedInt64Array arr = e;
		if (arr.size() >= 4) {
			return Vector2i((int32_t)std::floor((double)arr[2] / 256.0 / 32.0),
					(int32_t)std::floor((double)arr[3] / 256.0 / 32.0));
		}
	}
	return Variant();
}

bool BridgeQueueNative::is_priority_command(const String &cmd) const {
	if (cmd.is_empty()) {
		return false;
	}
	CharString utf8 = cmd.utf8();
	const char *raw = utf8.get_data();
	if (raw == nullptr) {
		return false;
	}
	const auto &set = priority_command_set();
	return set.find(std::string(raw, (size_t)utf8.length())) != set.end();
}

void BridgeQueueNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("coalesce_skips", "queue", "from_idx", "stop_at_barrier", "waiting_kind"),
			&BridgeQueueNative::coalesce_skips, DEFVAL(PackedByteArray()));
	ClassDB::bind_method(D_METHOD("classify_message", "msg"), &BridgeQueueNative::classify_message);
	ClassDB::bind_method(D_METHOD("classify_batch", "msgs"), &BridgeQueueNative::classify_batch);
	ClassDB::bind_method(D_METHOD("waiting_kind", "msg"), &BridgeQueueNative::waiting_kind);
	ClassDB::bind_method(D_METHOD("delta_chunk", "msg"), &BridgeQueueNative::delta_chunk);
	ClassDB::bind_method(D_METHOD("is_priority_command", "cmd"), &BridgeQueueNative::is_priority_command);
	ClassDB::bind_method(D_METHOD("set_ef_belt_lane", "on"), &BridgeQueueNative::set_ef_belt_lane);
	ClassDB::bind_method(D_METHOD("get_ef_belt_lane"), &BridgeQueueNative::get_ef_belt_lane);

	const StringName cls = get_class_static();
	ClassDB::bind_integer_constant(cls, "", "WK_PLAIN", WK_PLAIN);
	ClassDB::bind_integer_constant(cls, "", "WK_SNAPSHOT", WK_SNAPSHOT);
	ClassDB::bind_integer_constant(cls, "", "WK_BARRIER", WK_BARRIER);
	ClassDB::bind_integer_constant(cls, "", "WK_MASK", WK_MASK);
	ClassDB::bind_integer_constant(cls, "", "LANE_BULK", LANE_BULK);
	ClassDB::bind_integer_constant(cls, "", "LANE_ME", LANE_ME);
	ClassDB::bind_integer_constant(cls, "", "LANE_PRIO", LANE_PRIO);
	ClassDB::bind_integer_constant(cls, "", "LANE_CHUNK_DELTA", LANE_CHUNK_DELTA);
	ClassDB::bind_integer_constant(cls, "", "LANE_LIVE", LANE_LIVE);
	ClassDB::bind_integer_constant(cls, "", "LANE_LOD", LANE_LOD);
	ClassDB::bind_integer_constant(cls, "", "LANE_BELT", LANE_BELT);
	ClassDB::bind_integer_constant(cls, "", "LANE_SHIFT", LANE_SHIFT);
	ClassDB::bind_integer_constant(cls, "", "LANE_MASK", LANE_MASK);
	ClassDB::bind_integer_constant(cls, "", "FLAG_IS_DICT", FLAG_IS_DICT);
	ClassDB::bind_integer_constant(cls, "", "FLAG_HAS_R", FLAG_HAS_R);
	ClassDB::bind_integer_constant(cls, "", "FLAG_PRIO_BARRIER", FLAG_PRIO_BARRIER);
	ClassDB::bind_integer_constant(cls, "", "FLAG_BELT_BARRIER", FLAG_BELT_BARRIER);
	ClassDB::bind_integer_constant(cls, "", "FLAG_CHUNK_OR_ENTS", FLAG_CHUNK_OR_ENTS);
	ClassDB::bind_integer_constant(cls, "", "FLAG_IS_IE", FLAG_IS_IE);
	ClassDB::bind_integer_constant(cls, "", "FLAG_IS_DG", FLAG_IS_DG);
	ClassDB::bind_integer_constant(cls, "", "FLAG_IS_WELCOME", FLAG_IS_WELCOME);
	ClassDB::bind_integer_constant(cls, "", "FLAG_IS_READY", FLAG_IS_READY);
	ClassDB::bind_integer_constant(cls, "", "FLAG_IS_DEL", FLAG_IS_DEL);
}
