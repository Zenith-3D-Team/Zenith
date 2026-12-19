#pragma once
// Deterministic splitter prediction, backpressure, equivalence, and adaptive verification (pure C++, no Godot types).
// GPL-3.0 like the rest of Zenith.

#include <algorithm>
#include <cstdint>

namespace lines_v2 {

enum SplitConf : uint8_t {
	CONF_UNKNOWN = 0,
	CONF_LEARNING = 1,
	CONF_STABLE = 2,
	CONF_HIGH = 3,
	CONF_SUSTAINED = 4,
	CONF_PROVEN_INACTIVE = 5,
};

enum SplitPredMode : uint8_t {
	PMODE_EMPTY = 0,
	PMODE_BLOCKED = 1,
	PMODE_PACKED_FLOW = 2,
	PMODE_PARTIAL_BLOCK = 3,
	PMODE_PRIO_SAT = 4,
	PMODE_TRICKLE = 5,
	PMODE_MIXED = 6,
	PMODE_UNCERTAIN = 7,
};

enum SplitDiagEvent : uint8_t {
	SDIAG_NONE = 0,
	SDIAG_SYNC_PRED = 1,
	SDIAG_STATE_LEARNED = 2,
	SDIAG_VIS_EQUIV = 3,
	SDIAG_SAFETY_VERIFY = 4,
	SDIAG_CONF_INVAL = 5,
	SDIAG_PRED_WRONG = 6,
	SDIAG_DOWNSTREAM_WAKE = 7,
	SDIAG_SLEEPING = 8,
};

enum VerifyReason : uint8_t {
	VREASON_NONE = 0,
	VREASON_INIT = 1,
	VREASON_SCHEDULED_AUDIT = 2,
	VREASON_UNEXPECTED_ITEM = 3,
	VREASON_DOWNSTREAM_CHANGE = 4,
	VREASON_INSERTER = 5,
	VREASON_PRIO_CHANGE = 6,
	VREASON_FILTER_CHANGE = 7,
	VREASON_TOPOLOGY_CHANGE = 8,
	VREASON_CHUNK_ENTER = 9,
	VREASON_CONTRADICTION = 10,
	VREASON_BACKPRESSURE_UNCERTAIN = 11,
	VREASON_CLIENT_ASK = 12,
};

// Compact 4-bit bitmask helpers:
//   bit 0: out_turn=0, last_in=0
//   bit 1: out_turn=0, last_in=1
//   bit 2: out_turn=1, last_in=0
//   bit 3: out_turn=1, last_in=1
inline uint8_t split_state_bit(int out_turn, int last_in) {
	return uint8_t(1u << (((out_turn & 1) << 1) | (last_in & 1)));
}

inline int split_mask_popcount(uint8_t m) {
	m &= 0x0Fu;
	int c = 0;
	for (int i = 0; i < 4; ++i) {
		if ((m & (1u << i)) != 0) {
			++c;
		}
	}
	return c;
}

inline int split_mask_first_out(uint8_t m) {
	m &= 0x0Fu;
	const bool has0 = (m & 0x03u) != 0;
	const bool has1 = (m & 0x0Cu) != 0;
	if (has0 && !has1) {
		return 0;
	}
	if (has1 && !has0) {
		return 1;
	}
	return -1;
}

inline int split_mask_first_in(uint8_t m) {
	m &= 0x0Fu;
	const bool has0 = (m & 0x05u) != 0;
	const bool has1 = (m & 0x0Au) != 0;
	if (has0 && !has1) {
		return 0;
	}
	if (has1 && !has0) {
		return 1;
	}
	return -1;
}

struct SplitCrossRec {
	int64_t tick = -1;
	uint64_t uid = 0;
	int8_t src_half = -1;
	int8_t dst_out = -1;
	uint8_t flags = 0; // bit0 = both_in_ready, bit1 = both_out_free, bit2 = credited
	uint8_t pre_mask = 0x0F;
};

struct SplitPredState {
	// Rewind-safe fields (saved/restored in SideSave and BrokenSideBackup):
	uint8_t possible_states = 0x0F;
	uint8_t pred_mode = PMODE_UNCERTAIN;
	uint8_t confidence = CONF_UNKNOWN;
	uint8_t half_blocked_mask = 0; // bit0=in0, bit1=in1, bit2=out0, bit3=out1
	bool visually_equiv = false;
	int64_t last_crossing_tick = -1;
	int64_t next_crossing_tick = -1;
	int32_t output_space[2] = { 0, 0 };
	int64_t output_free_tick[2] = { 0, 0 };
	int64_t last_verified_tick = -1;
	int64_t next_audit_tick = 0;
	int32_t consec_verified = 0;
	int64_t last_in_crossing_tick[2] = { -1, -1 };
	int64_t topo_gen = -1;

	// Diagnostic counters & bounded crossing history (NOT rewound in SideSave):
	uint8_t last_diag_event = SDIAG_NONE;
	int64_t last_diag_tick = -1;
	uint8_t last_verify_reason = VREASON_INIT;
	int64_t pred_ok = 0;
	int64_t pred_bad = 0;
	int64_t checks_avoided = 0;
	int64_t diag_counts[9] = {};

	static constexpr int CROSS_HIST_CAP = 16;
	SplitCrossRec cross_hist[CROSS_HIST_CAP] = {};
	uint8_t cross_hist_n = 0;
	uint8_t cross_hist_head = 0;
	uint64_t cross_hist_total = 0;

	void clear_cross_hist() {
		cross_hist_n = 0;
		cross_hist_head = 0;
		cross_hist_total = 0;
	}

	void prune_cross_after(int64_t max_tick) {
		if (cross_hist_n == 0) {
			return;
		}
		const uint8_t last_idx = uint8_t((cross_hist_head + CROSS_HIST_CAP - 1) % CROSS_HIST_CAP);
		if (cross_hist[last_idx].tick <= max_tick) {
			return;
		}
		SplitCrossRec kept[CROSS_HIST_CAP];
		uint8_t kn = 0;
		const uint8_t start = uint8_t((cross_hist_head + CROSS_HIST_CAP - cross_hist_n) % CROSS_HIST_CAP);
		for (uint8_t i = 0; i < cross_hist_n; ++i) {
			const SplitCrossRec &r = cross_hist[(start + i) % CROSS_HIST_CAP];
			if (r.tick >= 0 && r.tick <= max_tick) {
				kept[kn++] = r;
			}
		}
		for (uint8_t i = 0; i < kn; ++i) {
			cross_hist[i] = kept[i];
		}
		cross_hist_n = kn;
		cross_hist_head = uint8_t(kn % CROSS_HIST_CAP);
	}

	void record_cross(int64_t tick, uint64_t uid, int src_half, int dst_out, bool both_in_ready,
			bool both_out_free, uint8_t pre_mask) {
		if (cross_hist_n > 0) {
			const uint8_t last_idx = uint8_t((cross_hist_head + CROSS_HIST_CAP - 1) % CROSS_HIST_CAP);
			if (cross_hist[last_idx].tick > tick) {
				prune_cross_after(tick);
			}
		}
		SplitCrossRec r;
		r.tick = tick;
		r.uid = uid;
		r.src_half = int8_t(src_half);
		r.dst_out = int8_t(dst_out);
		r.flags = uint8_t((both_in_ready ? 1u : 0u) | (both_out_free ? 2u : 0u));
		r.pre_mask = pre_mask & 0x0Fu;
		cross_hist[cross_hist_head] = r;
		cross_hist_head = uint8_t((cross_hist_head + 1) % CROSS_HIST_CAP);
		if (cross_hist_n < CROSS_HIST_CAP) {
			cross_hist_n++;
		}
		cross_hist_total++;
	}

	void record_diag(uint8_t ev, int64_t now) {
		last_diag_event = ev;
		last_diag_tick = now;
		if (ev < 9) {
			diag_counts[ev]++;
		}
	}
};

struct BackpressureState {
	int32_t tail_free_dist = 0;
	int64_t next_free_tick = 0;
	bool blocked = false;
	bool uncertain = false;
	int64_t computed_tick = -1;
	int64_t computed_serial = -1;
	uint32_t visit_gen = 0;
	int64_t ins_next_take_tick = -1;
	int32_t ins_take_cadence = 0;
};

struct DetSplitConfig {
	bool det_split = true; // Release default (0.3.3); set_det_split(false) keeps 100% legacy behavior
	bool state_recon = true;
	bool backpressure = true;
	bool equiv_routing = true;
	bool adaptive_verify = true;
	bool local_correct = true;
	bool split_diag = false;
	bool ask_suppress = true;

	bool on() const { return det_split; }
	bool recon_on() const { return det_split && state_recon; }
	bool bp_on() const { return det_split && backpressure; }
	bool equiv_on() const { return det_split && equiv_routing; }
	bool verify_on() const { return det_split && adaptive_verify; }
	bool local_on() const { return det_split && local_correct; }
	bool ask_suppress_on() const { return det_split && ask_suppress; }
};

struct SplitDiagRow {
	int64_t unit = 0;
	uint8_t side = 0;
	int64_t in_key[2] = { -1, -1 };
	int64_t out_key[2] = { -1, -1 };
	uint8_t pred_mode = PMODE_UNCERTAIN;
	uint8_t confidence = CONF_UNKNOWN;
	uint8_t possible_states = 0x0F;
	int8_t out_turn = 1;
	int8_t last_in = 1;
	int8_t in_prio = -1;
	int8_t out_prio = -1;
	int32_t filter = 0;
	uint8_t mode = 0;
	int64_t next_crossing_tick = -1;
	int64_t last_verified_tick = -1;
	uint8_t last_verify_reason = VREASON_INIT;
	uint8_t last_diag_event = SDIAG_NONE;
	int64_t last_diag_tick = -1;
	int64_t pred_ok = 0;
	int64_t pred_bad = 0;
	int64_t checks_avoided = 0;
	int32_t output_space[2] = { 0, 0 };
	uint8_t half_blocked_mask = 0;
	bool visually_equiv = false;
};

inline const char *split_mode_name(uint8_t m) {
	switch (m) {
		case PMODE_EMPTY: return "EMPTY";
		case PMODE_BLOCKED: return "BLOCKED";
		case PMODE_PACKED_FLOW: return "PACKED_FLOW";
		case PMODE_PARTIAL_BLOCK: return "PARTIAL_BLOCK";
		case PMODE_PRIO_SAT: return "PRIO_SAT";
		case PMODE_TRICKLE: return "TRICKLE";
		case PMODE_MIXED: return "MIXED";
		case PMODE_UNCERTAIN: return "UNCERTAIN";
		default: return "UNKNOWN";
	}
}

inline const char *split_conf_name(uint8_t c) {
	switch (c) {
		case CONF_UNKNOWN: return "UNKNOWN";
		case CONF_LEARNING: return "LEARNING";
		case CONF_STABLE: return "STABLE";
		case CONF_HIGH: return "HIGH";
		case CONF_SUSTAINED: return "SUSTAINED";
		case CONF_PROVEN_INACTIVE: return "PROVEN_INACTIVE";
		default: return "UNKNOWN";
	}
}

inline const char *verify_reason_name(uint8_t r) {
	switch (r) {
		case VREASON_NONE: return "NONE";
		case VREASON_INIT: return "INIT";
		case VREASON_SCHEDULED_AUDIT: return "SCHEDULED_AUDIT";
		case VREASON_UNEXPECTED_ITEM: return "UNEXPECTED_ITEM";
		case VREASON_DOWNSTREAM_CHANGE: return "DOWNSTREAM_CHANGE";
		case VREASON_INSERTER: return "INSERTER";
		case VREASON_PRIO_CHANGE: return "PRIO_CHANGE";
		case VREASON_FILTER_CHANGE: return "FILTER_CHANGE";
		case VREASON_TOPOLOGY_CHANGE: return "TOPOLOGY_CHANGE";
		case VREASON_CHUNK_ENTER: return "CHUNK_ENTER";
		case VREASON_CONTRADICTION: return "CONTRADICTION";
		case VREASON_BACKPRESSURE_UNCERTAIN: return "BACKPRESSURE_UNCERTAIN";
		case VREASON_CLIENT_ASK: return "CLIENT_ASK";
		default: return "NONE";
	}
}

inline const char *diag_event_name(uint8_t e) {
	switch (e) {
		case SDIAG_NONE: return "NONE";
		case SDIAG_SYNC_PRED: return "SYNC_PRED";
		case SDIAG_STATE_LEARNED: return "STATE_LEARNED";
		case SDIAG_VIS_EQUIV: return "VIS_EQUIV";
		case SDIAG_SAFETY_VERIFY: return "SAFETY_VERIFY";
		case SDIAG_CONF_INVAL: return "CONF_INVAL";
		case SDIAG_PRED_WRONG: return "PRED_WRONG";
		case SDIAG_DOWNSTREAM_WAKE: return "DOWNSTREAM_WAKE";
		case SDIAG_SLEEPING: return "SLEEPING";
		default: return "NONE";
	}
}

} // namespace lines_v2
