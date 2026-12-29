// Deterministic splitter prediction, backpressure, equivalence, and adaptive verification.
// Pure C++ (no Godot types). GPL-3.0 like the rest of Zenith.

#include "lines_v2.h"

#include <algorithm>
#include <climits>
#include <cmath>
#include <utility>
#include <vector>

namespace lines_v2 {

namespace {

constexpr int MAX_BP_DEPTH = 8;
constexpr size_t MAX_LOCAL_CORRECT_COMP_LINES = 64;
constexpr int MAX_BP_NODES = 32;

inline void emit_diag(SplitSide &S, uint8_t ev, int64_t now) {
	S.pred.record_diag(ev, now);
}

bool line_is_packed_homog(const Line &L, int32_t &kind, int32_t &stack, bool &has_items) {
	if (L.count() <= 0 || L.blocks.empty()) {
		return true;
	}
	for (size_t b = 0; b < L.blocks.size(); ++b) {
		const Block &B = L.blocks[b];
		if (B.n_gt != 0 || B.n_lt != 0) {
			return false;
		}
		if (b > 0) {
			const Block &prev = L.blocks[b - 1];
			if (B.place - (prev.place + prev.extent) != GAP) {
				return false;
			}
		}
		for (int32_t k = 0; k < B.count; ++k) {
			const Item &it = L.items[size_t(B.start + k)];
			if (it.spoil_tick != 0) {
				return false;
			}
			if (!has_items) {
				has_items = true;
				kind = it.kind;
				stack = it.stack;
			} else if (it.kind != kind || it.stack != stack) {
				return false;
			}
		}
	}
	return true;
}

int32_t line_stopped_barrier(const Engine &eng, const Line &L) {
	if (L.stopped_count <= 0) {
		return -1;
	}
	int32_t hindmost_stop_end = -1;
	for (int32_t pi : L.pieces) {
		const Piece &P = eng.pieces[size_t(pi)];
		if (P.stopped) {
			hindmost_stop_end = std::max(hindmost_stop_end, P.off + P.length);
		}
	}
	return hindmost_stop_end;
}

} // namespace

uint32_t Engine::next_bp_visit_gen() {
	++bp_visit_gen_;
	if (bp_visit_gen_ == 0) {
		for (Line &L : lines) {
			L.bp.visit_gen = 0;
		}
		bp_visit_gen_ = 1;
	}
	return bp_visit_gen_;
}

void Engine::reset_det_split_state() {
	bp_verify_asks_.clear();
	bp_visit_gen_ = 1;
	for (Line &L : lines) {
		L.bp = BackpressureState();
	}
	for (SplitSide &S : sides) {
		S.pred = SplitPredState();
	}
	mark_audit_heap_dirty();
}

void Engine::queue_bp_verify_ask(int64_t piece_key) {
	if (piece_key < 0) {
		return;
	}
	if (std::find(bp_verify_asks_.begin(), bp_verify_asks_.end(), piece_key) == bp_verify_asks_.end()) {
		bp_verify_asks_.push_back(piece_key);
	}
}

void Engine::advance_possible_states(SplitSide &S, int half, int out_h, bool both_in_ready, bool both_out_free,
		int64_t now) {
	if (!det_cfg.recon_on()) {
		return;
	}
	uint8_t cur = S.pred.possible_states & 0x0Fu;
	if (cur == 0) {
		cur = 0x0Fu;
	}
	const int pop = split_mask_popcount(cur);
	uint8_t next_mask = 0;
	const int det_out = 1 - (out_h & 1);
	const int det_in = (in_prio_game && S.in_prio >= 0) ? (1 - (S.in_prio & 1)) : (half & 1);

	if (pop == 1) {
		next_mask = split_state_bit(det_out, det_in);
	} else {
		// Retain ambiguity when speculative crossing could not distinguish states.
		const bool ambig_out = both_out_free && S.out_prio < 0 && S.filter == 0;
		const bool ambig_in = both_in_ready && S.in_prio < 0;
		for (int s = 0; s < 4; ++s) {
			if ((cur & (1u << s)) == 0) {
				continue;
			}
			const int old_ot = (s >> 1) & 1;
			const int old_li = s & 1;
			const int new_ot = ambig_out ? (1 - old_ot) : det_out;
			const int new_li = ambig_in ? (1 - old_li) : det_in;
			next_mask |= split_state_bit(new_ot, new_li);
		}
		if (next_mask == 0) {
			next_mask = cur;
		}
	}

	S.pred.possible_states = next_mask;
	S.pred.last_crossing_tick = now;
	S.pred.topo_gen = topo_gen_;
	if (half == 0 || half == 1) {
		S.pred.last_in_crossing_tick[half] = now;
	}
	const int u_out = split_mask_first_out(next_mask);
	const int u_in = split_mask_first_in(next_mask);
	if (u_out >= 0) {
		S.out_turn = int8_t(u_out);
	}
	if (u_in >= 0) {
		S.last_in = int8_t(u_in);
	}
}

bool Engine::eliminate_incompatible_states(SplitSide &S, uint64_t obs_uid, int64_t put_tick, int src_half,
		int dst_out, int64_t obs_tick, bool &contradiction) {
	contradiction = false;
	if (!det_cfg.recon_on()) {
		return false;
	}
	uint8_t cur = S.pred.possible_states & 0x0Fu;
	if (cur == 0) {
		cur = 0x0Fu;
	}
	const int prev_pop = split_mask_popcount(cur);
	const int next_in_fn = (in_prio_game && S.in_prio >= 0) ? (1 - (S.in_prio & 1)) : (src_half & 1);
	const int next_out = (dst_out == 0 || dst_out == 1) ? (1 - (dst_out & 1)) : -1;

	// Locate the matching historical crossing record in chronological ring order (oldest -> newest).
	int match_pos = -1;
	const uint8_t hist_n = S.pred.cross_hist_n;
	const uint8_t start = uint8_t((S.pred.cross_hist_head + SplitPredState::CROSS_HIST_CAP - hist_n) % SplitPredState::CROSS_HIST_CAP);
	auto hist_at_mut = [&](uint8_t pos) -> SplitCrossRec & {
		return S.pred.cross_hist[(start + pos) % SplitPredState::CROSS_HIST_CAP];
	};
	if (obs_uid != 0 && hist_n > 0) {
		for (int i = int(hist_n) - 1; i >= 0; --i) {
			const SplitCrossRec &r = hist_at_mut(uint8_t(i));
			if (r.uid == obs_uid && (put_tick < 0 || r.tick == put_tick) && r.tick <= obs_tick) {
				match_pos = i;
				break;
			}
		}
	}

	if (match_pos >= 0) {
		SplitCrossRec &rec = hist_at_mut(uint8_t(match_pos));
		const bool already_credited = (rec.flags & 4u) != 0;
		const bool hist_both_in = (rec.flags & 1u) != 0;
		const bool hist_both_out = (rec.flags & 2u) != 0;
		const uint8_t pre_mask = (rec.pre_mask & 0x0Fu) ? (rec.pre_mask & 0x0Fu) : 0x0Fu;

		uint8_t pre_filter = 0x0Fu;
		if (hist_both_out && S.out_prio < 0 && S.filter == 0 && (dst_out == 0 || dst_out == 1)) {
			pre_filter &= ((dst_out & 1) == 0) ? 0x03u : 0x0Cu;
		}
		if (hist_both_in && S.in_prio < 0 && (src_half == 0 || src_half == 1)) {
			const int req_last_in = 1 - (src_half & 1);
			pre_filter &= (req_last_in == 0) ? 0x05u : 0x0Au;
		}
		const bool mismatch_outcome = (dst_out >= 0 && rec.dst_out != dst_out) ||
				(src_half >= 0 && rec.src_half != src_half);
		const uint8_t survivors = pre_mask & pre_filter;

		if (survivors == 0 || mismatch_outcome) {
			contradiction = true;
			S.pred.pred_bad++;
			emit_diag(S, SDIAG_PRED_WRONG, obs_tick);
			S.pred.last_verify_reason = VREASON_CONTRADICTION;
			S.pred.visually_equiv = false;
			if (S.pred.last_crossing_tick <= rec.tick && (dst_out == 0 || dst_out == 1) &&
					(src_half == 0 || src_half == 1)) {
				const uint8_t post = split_state_bit(next_out, next_in_fn);
				S.pred.possible_states = post;
				S.pred.topo_gen = topo_gen_;
				S.out_turn = int8_t(next_out);
				S.last_in = int8_t(next_in_fn);
			}
			S.pred.confidence = CONF_UNKNOWN;
			S.pred.consec_verified = 0;
			schedule_next_audit(S, obs_tick);
			return false;
		}

		// Duplicate / already-credited observation of the same crossing must not re-credit confidence or pred_ok.
		if (already_credited) {
			return false;
		}
		rec.flags |= 4u;

		// Reconstruct from the historical crossing forward only when history still reaches the latest crossing.
		const bool hist_current = (hist_n > 0 && hist_at_mut(uint8_t(hist_n - 1)).tick >= S.pred.last_crossing_tick);
		if (hist_current && (dst_out == 0 || dst_out == 1) && (src_half == 0 || src_half == 1)) {
			uint8_t post = split_state_bit(next_out, next_in_fn);
			for (int k = match_pos + 1; k < int(hist_n); ++k) {
				const SplitCrossRec &rk = hist_at_mut(uint8_t(k));
				if (rk.tick > S.pred.last_crossing_tick) {
					break;
				}
				const int rk_out = 1 - (rk.dst_out & 1);
				const int rk_in = (in_prio_game && S.in_prio >= 0) ? (1 - (S.in_prio & 1)) : (rk.src_half & 1);
				if ((rk.flags & 4u) != 0) {
					// Confirmed crossing directly determines the post-crossing state.
					post = split_state_bit(rk_out, rk_in);
					continue;
				}
				// Unconfirmed speculative crossing: only trust the recorded outcome deterministically
				// when neither output nor input choice was ambiguous, or when its pre_mask was already
				// pinned to a single matching state. Otherwise widen the ambiguous bit(s) so speculative
				// cross_hist entries cannot falsely collapse possible_states to popcount 1 / taught=true.
				const bool rk_both_in = (rk.flags & 1u) != 0;
				const bool rk_both_out = (rk.flags & 2u) != 0;
				const bool ambig_out = rk_both_out && S.out_prio < 0 && S.filter == 0;
				const bool ambig_in = rk_both_in && S.in_prio < 0;
				const bool trusted_det = (!ambig_out && !ambig_in) ||
						(split_mask_popcount(rk.pre_mask) == 1 && (post & rk.pre_mask) != 0 &&
						 (!ambig_out || (post & uint8_t(0x03u << ((rk.dst_out & 1) * 2))) != 0) &&
						 (!ambig_in || (post & uint8_t(0x05u << (1 - (rk.src_half & 1)))) != 0));
				if (trusted_det) {
					post = split_state_bit(rk_out, rk_in);
				} else {
					uint8_t next_post = 0;
					const int o_min = ambig_out ? 0 : rk_out;
					const int o_max = ambig_out ? 1 : rk_out;
					const int i_min = ambig_in ? 0 : rk_in;
					const int i_max = ambig_in ? 1 : rk_in;
					for (int no = o_min; no <= o_max; ++no) {
						for (int ni = i_min; ni <= i_max; ++ni) {
							next_post |= split_state_bit(no, ni);
						}
					}
					if (next_post != 0) {
						post = next_post;
					}
				}
			}
			if ((cur & post) != 0) {
				post = uint8_t(cur & post);
			}
			S.pred.possible_states = post;
			S.pred.topo_gen = topo_gen_;
			const int new_pop = split_mask_popcount(post);
			const int u_out = split_mask_first_out(post);
			const int u_in = split_mask_first_in(post);
			if (u_out >= 0) {
				S.out_turn = int8_t(u_out);
			}
			if (u_in >= 0) {
				S.last_in = int8_t(u_in);
			}
			S.pred.pred_ok++;
			S.pred.last_verified_tick = obs_tick;
			if (new_pop == 1 && (prev_pop > 1 || !S.taught)) {
				S.taught = true;
				emit_diag(S, SDIAG_STATE_LEARNED, obs_tick);
				if (S.pred.confidence < CONF_LEARNING) {
					S.pred.confidence = CONF_LEARNING;
				}
			} else if (new_pop == 1) {
				S.taught = true;
			} else if (S.pred.confidence > CONF_LEARNING) {
				S.pred.confidence = CONF_LEARNING;
			}
			return true;
		}
		S.pred.pred_ok++;
		S.pred.last_verified_tick = obs_tick;
		return true;
	}

	// No retained historical crossing record: do NOT credit confidence or pred_ok; only reconcile unweighted current tick if uncrossed.
	if (put_tick >= 0 && S.pred.last_crossing_tick > put_tick) {
		return false;
	}
	if ((dst_out == 0 || dst_out == 1) && (src_half == 0 || src_half == 1) &&
			(put_tick < 0 || put_tick >= S.pred.last_crossing_tick)) {
		uint8_t post = split_state_bit(next_out, next_in_fn);
		if ((cur & post) != 0 && prev_pop > 1) {
			post = uint8_t(cur & post);
		}
		S.pred.possible_states = post;
		S.pred.topo_gen = topo_gen_;
		const int new_pop = split_mask_popcount(post);
		const int u_out = split_mask_first_out(post);
		const int u_in = split_mask_first_in(post);
		if (u_out >= 0) {
			S.out_turn = int8_t(u_out);
		}
		if (u_in >= 0) {
			S.last_in = int8_t(u_in);
		}
		if (new_pop == 1 && (prev_pop > 1 || !S.taught)) {
			S.taught = true;
			emit_diag(S, SDIAG_STATE_LEARNED, obs_tick);
		} else if (new_pop == 1) {
			S.taught = true;
		}
	}
	return false;
}

void Engine::compute_line_backpressure(int32_t li, int64_t now) {
	if (!det_cfg.bp_on() || li < 0 || size_t(li) >= lines.size()) {
		return;
	}
	if (lines[size_t(li)].bp.computed_tick == now && lines[size_t(li)].bp.computed_serial == serial_) {
		return;
	}
	const uint32_t gen = next_bp_visit_gen();
	int nodes = 0;

	struct BpRes {
		int32_t tail_free_dist;
		int64_t next_free_tick;
		bool blocked;
		bool uncertain;
	};

	auto eval = [&](auto &self, int32_t cur_li, int depth) -> BpRes {
		if (cur_li < 0 || size_t(cur_li) >= lines.size()) {
			return { 0, INT64_MAX, false, true };
		}
		Line &L = lines[size_t(cur_li)];
		if (L.bp.computed_tick == now && L.bp.computed_serial == serial_ && depth > 0) {
			return { L.bp.tail_free_dist, L.bp.next_free_tick, L.bp.blocked, L.bp.uncertain };
		}
		if (L.bp.visit_gen == gen || depth >= MAX_BP_DEPTH || nodes >= MAX_BP_NODES) {
			L.bp.uncertain = true;
			return { 0, now, false, true };
		}
		L.bp.visit_gen = gen;
		++nodes;

		const int32_t sp = std::max<int32_t>(1, L.speed);
		const int32_t stop_end = line_stopped_barrier(*this, L);
		const bool back_stopped = (L.stopped_count > 0 && !L.pieces.empty() && pieces[size_t(L.pieces.back())].stopped);

		int32_t free_back = 0;
		if (back_stopped || L.length <= 0) {
			free_back = 0;
		} else if (L.blocks.empty()) {
			free_back = L.length;
		} else {
			const int32_t hind = L.blocks.back().place + L.blocks.back().extent;
			free_back = std::max<int32_t>(0, L.length - (hind + GAP));
		}

		BpRes res{ free_back, now, false, false };
		const bool ins_pending = L.bp.ins_next_take_tick >= now;

		if (back_stopped) {
			res.tail_free_dist = 0;
			res.blocked = true;
			res.next_free_tick = INT64_MAX;
			res.uncertain = false;
		} else if (stop_end >= 0 && free_back == 0 && !L.blocks.empty() &&
				(L.blocks.back().place + L.blocks.back().extent) >= stop_end) {
			if (ins_pending) {
				res.tail_free_dist = 0;
				res.blocked = false;
				res.next_free_tick = L.bp.ins_next_take_tick;
				res.uncertain = false;
			} else {
				res.tail_free_dist = 0;
				res.blocked = true;
				res.next_free_tick = INT64_MAX;
				res.uncertain = false;
			}
		} else if (free_back > 0) {
			res.tail_free_dist = free_back;
			res.blocked = false;
			res.next_free_tick = now;
			res.uncertain = false;
		} else {
			// Line is currently packed to its back (free_back == 0); check front/end drain.
			switch (L.end) {
				case END_DEAD: {
					if (ins_pending) {
						res.blocked = false;
						res.next_free_tick = L.bp.ins_next_take_tick;
					} else {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
					}
					break;
				}
				case END_SINK: {
					if (!L.sink_free || L.stand_still || L.sink_budget == 0) {
						if (ins_pending) {
							res.blocked = false;
							res.next_free_tick = L.bp.ins_next_take_tick;
							res.uncertain = false;
						} else {
							res.blocked = true;
							res.next_free_tick = INT64_MAX;
							res.uncertain = (!L.sink_loader && !L.stand_still);
						}
					} else if (L.sink_budget > 0) {
						res.blocked = false;
						res.next_free_tick = now + 1;
						res.uncertain = false;
					} else {
						const int32_t front_place = L.blocks.empty() ? 0 : L.blocks.front().place;
						const int64_t ticks_to_exit = (L.sink_loader && drain_takes(front_place, sp))
								? 1
								: std::max<int64_t>(1, (front_place + sp) / sp);
						res.blocked = false;
						res.next_free_tick = now + ticks_to_exit;
						res.uncertain = false;
					}
					break;
				}
				case END_NEXT: {
					if (L.next_line < 0 || size_t(L.next_line) >= lines.size()) {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = true;
						break;
					}
					const BpRes child = self(self, L.next_line, depth + 1);
					const Line &NL = lines[size_t(L.next_line)];
					const int32_t nsp = std::max<int32_t>(1, NL.speed);
					if (child.tail_free_dist > 0 && !child.blocked) {
						res.blocked = false;
						res.next_free_tick = std::max(now, child.next_free_tick);
						res.uncertain = child.uncertain;
					} else if (!child.blocked && child.next_free_tick < INT64_MAX) {
						const int64_t tier_lag = (sp < nsp) ? 0 : std::max<int64_t>(0, (GAP + sp - 1) / sp - (GAP + nsp - 1) / nsp);
						res.blocked = false;
						res.next_free_tick = child.next_free_tick + 1 + tier_lag;
						res.uncertain = child.uncertain;
					} else if (ins_pending) {
						res.blocked = false;
						res.next_free_tick = L.bp.ins_next_take_tick;
						res.uncertain = false;
					} else {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = child.uncertain;
					}
					break;
				}
				case END_SPLIT: {
					if (L.jn < 0 || size_t(L.jn) >= sides.size()) {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = true;
						break;
					}
					const SplitSide &NS = sides[size_t(L.jn)];
					bool mh = false;
					const uint64_t fuid = L.count() > 0 ? L.items[size_t(L.head)].uid : 0;
					if (held_at_split(NS, L.jn_half, L, now, fuid, mh)) {
						int64_t hold_end = INT64_MAX;
						for (const Hold &hd : NS.holds[L.jn_half]) {
							if (hd.from <= now && now <= hd.until && hd.until < hold_end) {
								hold_end = hd.until;
							}
						}
						if (ins_pending) {
							res.blocked = false;
							res.next_free_tick = L.bp.ins_next_take_tick;
						} else {
							res.blocked = true;
							res.next_free_tick = (hold_end < INT64_MAX) ? (hold_end + 1) : INT64_MAX;
						}
						res.uncertain = false;
						break;
					}
					if (NS.mode == MODE_OBSERVED) {
						res.blocked = !ins_pending;
						res.next_free_tick = ins_pending ? L.bp.ins_next_take_tick : INT64_MAX;
						res.uncertain = true;
						break;
					}
					int cand_outs[2] = { -1, -1 };
					int nc = 0;
					if (NS.filter != 0 && L.count() > 0) {
						const int fh = NS.out_prio >= 0 ? NS.out_prio : 0;
						cand_outs[0] = filter_takes(NS.filter, L.items[size_t(L.head)].kind, L.items[size_t(L.head)].uid) ? fh : (1 - fh);
						nc = 1;
					} else {
						cand_outs[0] = 0;
						cand_outs[1] = 1;
						nc = 2;
					}
					bool any_open = false;
					bool any_unc = false;
					int64_t best_tick = INT64_MAX;
					for (int ci = 0; ci < nc; ++ci) {
						const int oh = cand_outs[ci];
						const int32_t oli = NS.out_line[oh];
						if (oli < 0) {
							any_unc = true;
							continue;
						}
						const BpRes cr = self(self, oli, depth + 1);
						if (!cr.blocked) {
							any_open = true;
							best_tick = std::min(best_tick, cr.next_free_tick + (cr.tail_free_dist > 0 ? 0 : 1));
						}
						if (cr.uncertain) {
							any_unc = true;
						}
					}
					if (any_open) {
						res.blocked = false;
						res.next_free_tick = best_tick;
						res.uncertain = any_unc;
					} else if (ins_pending) {
						res.blocked = false;
						res.next_free_tick = L.bp.ins_next_take_tick;
						res.uncertain = false;
					} else {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = any_unc;
					}
					break;
				}
				case END_SIDE: {
					if (L.jn < 0 || size_t(L.jn) >= joins.size()) {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = true;
						break;
					}
					const SideJoin &NJ = joins[size_t(L.jn)];
					bool j_held = false;
					for (const Hold &hd : NJ.holds) {
						if (hd.from <= now && now <= hd.until) {
							j_held = true;
							break;
						}
					}
					if (j_held) {
						res.blocked = !ins_pending;
						res.next_free_tick = ins_pending ? L.bp.ins_next_take_tick : INT64_MAX;
						res.uncertain = false;
						break;
					}
					if (NJ.main_line < 0 || NJ.main_piece < 0) {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = true;
						break;
					}
					const Line &ML = lines[size_t(NJ.main_line)];
					const int32_t join_pos = pieces[size_t(NJ.main_piece)].off + NJ.n;
					bool slot_busy = false;
					for (const Block &B : ML.blocks) {
						if (B.place + B.extent < join_pos - GAP) {
							continue;
						}
						if (B.place > join_pos + GAP) {
							break;
						}
						int32_t d = B.place;
						for (int32_t k = 0; k < B.count; ++k) {
							if (k > 0) {
								d += ML.items[size_t(B.start + k)].gap;
							}
							if (std::abs(d - join_pos) < GAP) {
								slot_busy = true;
								break;
							}
						}
						if (slot_busy) {
							break;
						}
					}
					const BpRes mr = self(self, NJ.main_line, depth + 1);
					if (!slot_busy) {
						res.blocked = false;
						res.next_free_tick = now;
						res.uncertain = mr.uncertain;
					} else if (!mr.blocked && mr.next_free_tick < INT64_MAX) {
						res.blocked = false;
						res.next_free_tick = mr.next_free_tick + 1;
						res.uncertain = mr.uncertain;
					} else if (ins_pending) {
						res.blocked = false;
						res.next_free_tick = L.bp.ins_next_take_tick;
						res.uncertain = false;
					} else {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = mr.uncertain;
					}
					break;
				}
				default: { // END_OBSERVED
					if (ins_pending) {
						res.blocked = false;
						res.next_free_tick = L.bp.ins_next_take_tick;
						res.uncertain = false;
					} else {
						res.blocked = true;
						res.next_free_tick = INT64_MAX;
						res.uncertain = true;
					}
					break;
				}
			}
		}

		L.bp.tail_free_dist = res.tail_free_dist;
		L.bp.next_free_tick = res.next_free_tick;
		L.bp.blocked = res.blocked;
		L.bp.uncertain = res.uncertain;
		L.bp.computed_tick = now;
		L.bp.computed_serial = serial_;
		return res;
	};

	eval(eval, li, 0);
}

void Engine::predict_side_output_space(SplitSide &S, int64_t now) {
	if (!det_cfg.on()) {
		return;
	}
	int32_t new_space[2] = { S.pred.output_space[0], S.pred.output_space[1] };
	int64_t new_free[2] = { S.pred.output_free_tick[0], S.pred.output_free_tick[1] };
	uint8_t new_mask = S.pred.half_blocked_mask;
	for (int h = 0; h < 2; ++h) {
		const int32_t oli = S.out_line[h];
		const uint8_t out_bit = uint8_t(1u << (2 + h));
		if (oli < 0 || size_t(oli) >= lines.size()) {
			new_space[h] = 0;
			new_free[h] = INT64_MAX;
			new_mask |= out_bit;
			continue;
		}
		Line &D = lines[size_t(oli)];
		const bool back_stopped = (D.stopped_count > 0 && !D.pieces.empty() && pieces[size_t(D.pieces.back())].stopped);
		if (back_stopped) {
			new_space[h] = 0;
			new_free[h] = INT64_MAX;
			new_mask |= out_bit;
			D.bp.uncertain = false;
		} else if (D.blocks.empty()) {
			new_space[h] = std::max<int32_t>(0, D.length);
			new_free[h] = now;
			new_mask &= uint8_t(~out_bit);
			D.bp.uncertain = false;
		} else {
			const int32_t hind = D.blocks.back().place + D.blocks.back().extent;
			const int32_t space = std::max<int32_t>(0, D.length - (hind + GAP));
			new_space[h] = space;
			if (space > 0) {
				new_free[h] = now;
				new_mask &= uint8_t(~out_bit);
				D.bp.uncertain = false;
			} else if (det_cfg.bp_on()) {
				compute_line_backpressure(oli, now);
				new_free[h] = D.bp.next_free_tick;
				if (D.bp.blocked) {
					new_mask |= out_bit;
				} else {
					new_mask &= uint8_t(~out_bit);
				}
			} else {
				new_free[h] = INT64_MAX;
				new_mask |= out_bit;
			}
		}
	}
	if (new_space[0] != S.pred.output_space[0] || new_space[1] != S.pred.output_space[1] ||
			new_free[0] != S.pred.output_free_tick[0] || new_free[1] != S.pred.output_free_tick[1] ||
			new_mask != S.pred.half_blocked_mask) {
		touch_side(S, true);
		S.pred.output_space[0] = new_space[0];
		S.pred.output_space[1] = new_space[1];
		S.pred.output_free_tick[0] = new_free[0];
		S.pred.output_free_tick[1] = new_free[1];
		S.pred.half_blocked_mask = new_mask;
	}
}

void Engine::classify_split_mode(SplitSide &S, int64_t now) {
	if (!det_cfg.on()) {
		return;
	}
	const bool out_valid[2] = { S.out_line[0] >= 0 && size_t(S.out_line[0]) < lines.size(),
		S.out_line[1] >= 0 && size_t(S.out_line[1]) < lines.size() };
	const bool out_blocked[2] = { !out_valid[0] || (S.pred.half_blocked_mask & 0x04u) != 0,
		!out_valid[1] || (S.pred.half_blocked_mask & 0x08u) != 0 };
	const bool out_uncertain[2] = { out_valid[0] && lines[size_t(S.out_line[0])].bp.uncertain,
		out_valid[1] && lines[size_t(S.out_line[1])].bp.uncertain };

	bool in_any_items = false;
	bool in_any_packed = false;
	bool in_any_sparse = false;
	bool in_any_held = false;
	uint8_t new_mask = S.pred.half_blocked_mask;

	// Per-half input blocking check: never couples half 0 and half 1 or lets a flowing sibling unblock a held/blocked half.
	for (int h = 0; h < 2; ++h) {
		const uint8_t in_bit = uint8_t(1u << h);
		new_mask &= uint8_t(~in_bit);
		const int32_t ili = S.in_line[h];
		if (ili < 0 || size_t(ili) >= lines.size()) {
			continue;
		}
		const Line &IL = lines[size_t(ili)];
		if (IL.count() <= 0 || IL.blocks.empty()) {
			continue;
		}
		in_any_items = true;
		const Item &front = IL.items[size_t(IL.head)];
		const int32_t fplace = IL.blocks[0].place;
		bool packed_front = false;
		if (fplace <= IL.speed && IL.count() >= 2) {
			const int32_t g1 = IL.blocks[0].count >= 2
					? IL.items[size_t(IL.head) + 1].gap
					: (IL.blocks.size() >= 2 ? (IL.blocks[1].place - fplace) : INT32_MAX);
			packed_front = (g1 <= GAP + IL.speed);
		}
		if (packed_front) {
			in_any_packed = true;
		} else {
			in_any_sparse = true;
		}

		bool mh = false;
		const bool is_held = held_at_split(S, h, IL, now, front.uid, mh);
		if (is_held) {
			in_any_held = true;
			new_mask |= in_bit;
			continue;
		}
		if (fplace == 0) {
			bool can_cross_any = false;
			if (S.filter != 0) {
				const int fh = S.out_prio >= 0 ? S.out_prio : 0;
				const int target = filter_takes(S.filter, front.kind, front.uid) ? fh : (1 - fh);
				can_cross_any = out_valid[target] && (!out_blocked[target] || S.pred.output_space[target] > 0);
			} else {
				can_cross_any = (out_valid[0] && (!out_blocked[0] || S.pred.output_space[0] > 0)) ||
						(out_valid[1] && (!out_blocked[1] || S.pred.output_space[1] > 0));
			}
			if (!can_cross_any) {
				new_mask |= in_bit;
			}
		}
	}

	bool out_any_items = false;
	for (int h = 0; h < 2; ++h) {
		if (out_valid[h] && lines[size_t(S.out_line[h])].count() > 0) {
			out_any_items = true;
		}
	}
	const bool any_out_open = (out_valid[0] && (!out_blocked[0] || S.pred.output_space[0] > 0)) ||
			(out_valid[1] && (!out_blocked[1] || S.pred.output_space[1] > 0));
	const bool both_out_blocked = out_blocked[0] && out_blocked[1];
	const bool one_out_blocked = (out_valid[0] && out_blocked[0]) != (out_valid[1] && out_blocked[1]);
	uint8_t new_mode = S.pred.pred_mode;

	if (S.mode == MODE_OBSERVED) {
		new_mode = PMODE_UNCERTAIN;
	} else if (!in_any_items && !out_any_items) {
		new_mode = PMODE_EMPTY;
	} else if (both_out_blocked && !any_out_open) {
		new_mode = PMODE_BLOCKED;
	} else if (in_any_held) {
		const bool both_in_blocked = ((new_mask & 0x03u) == 0x03u);
		if (both_in_blocked) {
			new_mode = PMODE_BLOCKED;
		} else if (one_out_blocked) {
			new_mode = PMODE_PARTIAL_BLOCK;
		} else {
			new_mode = PMODE_TRICKLE;
		}
	} else if ((out_uncertain[0] || out_uncertain[1]) && split_mask_popcount(S.pred.possible_states) > 1) {
		new_mode = PMODE_UNCERTAIN;
	} else if (S.out_prio >= 0 && S.filter == 0) {
		const int pri = S.out_prio & 1;
		if (out_valid[pri] && out_blocked[pri] && out_valid[1 - pri] && !out_blocked[1 - pri]) {
			new_mode = PMODE_PRIO_SAT;
		} else if (in_any_packed && !in_any_sparse && any_out_open) {
			new_mode = PMODE_PACKED_FLOW;
		} else if (in_any_sparse && !in_any_packed) {
			new_mode = PMODE_TRICKLE;
		} else {
			new_mode = PMODE_MIXED;
		}
	} else if (one_out_blocked) {
		new_mode = PMODE_PARTIAL_BLOCK;
	} else if (!in_any_items) {
		new_mode = PMODE_EMPTY;
	} else if (in_any_packed && !in_any_sparse) {
		new_mode = PMODE_PACKED_FLOW;
	} else if (in_any_sparse && !in_any_packed) {
		new_mode = PMODE_TRICKLE;
	} else {
		new_mode = PMODE_MIXED;
	}

	int64_t earliest = INT64_MAX;
	for (int h = 0; h < 2; ++h) {
		const int32_t ili = S.in_line[h];
		if (ili < 0 || size_t(ili) >= lines.size() || (new_mask & uint8_t(1u << h)) != 0) {
			continue;
		}
		const Line &IL = lines[size_t(ili)];
		if (IL.blocks.empty()) {
			continue;
		}
		const int32_t sp = std::max<int32_t>(1, IL.speed);
		const int64_t reach_tick = now + (IL.blocks[0].place + sp - 1) / sp;
		int64_t out_ready = INT64_MAX;
		if (S.filter != 0) {
			const int fh = S.out_prio >= 0 ? S.out_prio : 0;
			const int target = filter_takes(S.filter, IL.items[size_t(IL.head)].kind, IL.items[size_t(IL.head)].uid) ? fh : (1 - fh);
			out_ready = S.pred.output_free_tick[target];
		} else {
			out_ready = std::min(S.pred.output_free_tick[0], S.pred.output_free_tick[1]);
		}
		if (out_ready < INT64_MAX) {
			earliest = std::min(earliest, std::max(reach_tick, out_ready));
		}
	}
	const int64_t new_next = (earliest == INT64_MAX) ? -1 : earliest;
	const bool new_equiv = det_cfg.equiv_on() ? check_visual_equivalence(S) : false;
	if (new_mask != S.pred.half_blocked_mask || new_mode != S.pred.pred_mode ||
			new_next != S.pred.next_crossing_tick || new_equiv != S.pred.visually_equiv) {
		touch_side(S, true);
		S.pred.half_blocked_mask = new_mask;
		S.pred.pred_mode = new_mode;
		S.pred.next_crossing_tick = new_next;
		S.pred.visually_equiv = new_equiv;
	}
}

void Engine::propagate_upstream_change(int32_t changed_line, int64_t now, uint8_t reason) {
	if (!det_cfg.bp_on() || changed_line < 0 || size_t(changed_line) >= lines.size()) {
		return;
	}
	int32_t q_line[MAX_BP_NODES];
	int q_depth[MAX_BP_NODES];
	int32_t seen[MAX_BP_NODES];
	int head = 0, tail = 0, seen_n = 0;

	auto has_seen = [&](int32_t li) -> bool {
		for (int i = 0; i < seen_n; ++i) {
			if (seen[i] == li) {
				return true;
			}
		}
		return false;
	};
	auto enqueue = [&](int32_t li, int d) {
		if (li < 0 || size_t(li) >= lines.size()) {
			return;
		}
		if (masked_ && !mask_[size_t(li)]) {
			return;
		}
		if (has_seen(li)) {
			return;
		}
		if (tail >= MAX_BP_NODES || seen_n >= MAX_BP_NODES) {
			const Line &BL = lines[size_t(li)];
			if (!BL.pieces.empty()) {
				queue_bp_verify_ask(pieces[size_t(BL.pieces.front())].key);
			}
			return;
		}
		seen[seen_n++] = li;
		q_line[tail] = li;
		q_depth[tail] = d;
		++tail;
	};

	enqueue(changed_line, 0);
	while (head < tail) {
		const int32_t li = q_line[head];
		const int depth = q_depth[head];
		++head;

		Line &L = lines[size_t(li)];
		const bool had_prev = (L.bp.computed_tick >= 0);
		const bool prev_blocked = L.bp.blocked;
		const int64_t prev_next_free = L.bp.next_free_tick;
		const int32_t prev_tail_dist = L.bp.tail_free_dist;
		const bool prev_uncertain = L.bp.uncertain;
		L.bp.computed_tick = -1;
		L.bp.computed_serial = -1;
		compute_line_backpressure(li, now);

		if (L.bp.uncertain && !L.pieces.empty()) {
			queue_bp_verify_ask(pieces[size_t(L.pieces.front())].key);
		}
		if (depth > 0 && had_prev && L.bp.blocked == prev_blocked && L.bp.next_free_tick == prev_next_free &&
				L.bp.tail_free_dist == prev_tail_dist && L.bp.uncertain == prev_uncertain) {
			continue; // Propagate only changed output availability, occupancy, ordering, or timing.
		}
		if (depth >= MAX_BP_DEPTH) {
			if (!L.pieces.empty() && (!L.feeders.empty() || !L.jlinks.empty())) {
				queue_bp_verify_ask(pieces[size_t(L.pieces.front())].key);
			}
			continue;
		}
		for (int32_t f : L.feeders) {
			if (f >= 0 && size_t(f) < lines.size()) {
				if (!masked_ || mask_[size_t(f)]) {
					lines[size_t(f)].awake = true;
					enqueue(f, depth + 1);
				}
			}
		}
		for (int32_t jl : L.jlinks) {
			if (jl < 0 || size_t(jl) >= lines.size()) {
				continue;
			}
			if (masked_ && !mask_[size_t(jl)]) {
				continue;
			}
			Line &JL = lines[size_t(jl)];
			if (JL.end == END_SPLIT && JL.jn >= 0 && size_t(JL.jn) < sides.size()) {
				if (masked_ && !smask_[size_t(JL.jn)]) {
					continue;
				}
				SplitSide &S = sides[size_t(JL.jn)];
				const int out_h = (S.out_line[0] == li) ? 0 : (S.out_line[1] == li ? 1 : -1);
				if (out_h < 0) {
					continue;
				}
				predict_side_output_space(S, now);
				classify_split_mode(S, now);
				emit_diag(S, SDIAG_DOWNSTREAM_WAKE, now);
				if (L.bp.uncertain) {
					const int64_t ask_key = !L.pieces.empty() ? pieces[size_t(L.pieces.front())].key : -1;
					queue_bp_verify_ask(ask_key);
					S.pred.last_verify_reason = VREASON_BACKPRESSURE_UNCERTAIN;
				} else if (reason != VREASON_NONE) {
					S.pred.last_verify_reason = reason;
				}
				// Wake ONLY relevant active/unblocked input halves of S (never unaffected stationary siblings or 1 - S.side).
				for (int ih = 0; ih < 2; ++ih) {
					const int32_t ili = S.in_line[ih];
					if (ili < 0 || size_t(ili) >= lines.size() || (masked_ && !mask_[size_t(ili)])) {
						continue;
					}
					Line &IL = lines[size_t(ili)];
					if (IL.count() <= 0) {
						continue;
					}
					if (S.filter != 0) {
						const int fh = S.out_prio >= 0 ? S.out_prio : 0;
						const int target = filter_takes(S.filter, IL.items[size_t(IL.head)].kind, IL.items[size_t(IL.head)].uid) ? fh : (1 - fh);
						if (target != out_h) {
							continue;
						}
					}
					if ((S.pred.half_blocked_mask & uint8_t(1u << ih)) == 0 || S.pred.output_space[out_h] > 0) {
						IL.awake = true;
						enqueue(ili, depth + 1);
					}
				}
			} else if (JL.end == END_SIDE && JL.jn >= 0 && size_t(JL.jn) < joins.size()) {
				if (joins[size_t(JL.jn)].main_line == li && JL.count() > 0) {
					JL.awake = true;
					enqueue(jl, depth + 1);
				}
			}
		}
	}
}

bool Engine::check_visual_equivalence(const SplitSide &S) const {
	if (!det_cfg.equiv_on() || S.filter != 0 || S.mode != MODE_RULE) {
		return false;
	}
	// Cheap O(1) ambiguity and topology rejections BEFORE scanning any line items.
	const int pop = split_mask_popcount(S.pred.possible_states);
	if (pop > 1) {
		if (S.in_prio >= 0 || S.out_prio >= 0) {
			return false; // Resolve ambiguity before priority decisions.
		}
		if (split_mask_first_out(S.pred.possible_states) < 0) {
			if (S.out_line[0] < 0 || S.out_line[1] < 0) {
				return false;
			}
			if (S.pred.output_space[0] != S.pred.output_space[1] ||
					S.pred.output_free_tick[0] != S.pred.output_free_tick[1]) {
				return false;
			}
		}
	}
	int active_ins = 0;
	for (int h = 0; h < 2; ++h) {
		if (S.in_line[h] >= 0 && size_t(S.in_line[h]) < lines.size()) {
			const Line &IL = lines[size_t(S.in_line[h])];
			if (IL.bp.ins_next_take_tick >= 0) {
				return false; // Preserve item identity for inserter pickups.
			}
			if (IL.count() > 0) {
				++active_ins;
			}
		}
		if (S.out_line[h] >= 0 && size_t(S.out_line[h]) < lines.size()) {
			const Line &OL = lines[size_t(S.out_line[h])];
			if (OL.bp.ins_next_take_tick >= 0) {
				return false; // Preserve item identity for inserter pickups.
			}
			// Do not suppress ambiguity ahead of a downstream filtered/priority splitter.
			if (OL.end == END_SPLIT && OL.jn >= 0 && size_t(OL.jn) < sides.size()) {
				const SplitSide &DS = sides[size_t(OL.jn)];
				if (DS.filter != 0 || DS.in_prio >= 0 || DS.out_prio >= 0) {
					return false;
				}
			}
		}
	}
	if (pop > 1 && split_mask_first_in(S.pred.possible_states) < 0 && active_ins == 2) {
		const Line &A = lines[size_t(S.in_line[0])];
		const Line &B = lines[size_t(S.in_line[1])];
		if (A.speed != B.speed || A.blocks.empty() || B.blocks.empty() ||
				A.blocks[0].place != B.blocks[0].place) {
			return false;
		}
	}
	int32_t kind = 0;
	int32_t stack = 1;
	bool has_items = false;
	auto check_line_homog = [&](const Line &L) -> bool {
		if (!L.homog_valid_) {
			int32_t lk = 0;
			int32_t ls = 1;
			bool lh = false;
			L.homog_ok_ = line_is_packed_homog(L, lk, ls, lh);
			L.homog_has_ = lh;
			L.homog_kind_ = lk;
			L.homog_stack_ = ls;
			L.homog_valid_ = true;
		}
		if (!L.homog_ok_) {
			return false;
		}
		if (L.homog_has_) {
			if (!has_items) {
				has_items = true;
				kind = L.homog_kind_;
				stack = L.homog_stack_;
			} else if (L.homog_kind_ != kind || L.homog_stack_ != stack) {
				return false;
			}
		}
		return true;
	};
	for (int h = 0; h < 2; ++h) {
		if (S.in_line[h] >= 0 && size_t(S.in_line[h]) < lines.size() && !check_line_homog(lines[size_t(S.in_line[h])])) {
			return false;
		}
		if (S.out_line[h] >= 0 && size_t(S.out_line[h]) < lines.size() && !check_line_homog(lines[size_t(S.out_line[h])])) {
			return false;
		}
	}
	return has_items;
}

int64_t Engine::confidence_interval(uint8_t conf, uint8_t mode) {
	switch (conf) {
		case CONF_UNKNOWN: return 2;
		case CONF_LEARNING: return 6;
		case CONF_STABLE: return 30;
		case CONF_HIGH: return 120;
		case CONF_SUSTAINED: return (mode == PMODE_MIXED) ? 30 : 450;
		case CONF_PROVEN_INACTIVE: return 600;
		default: return 2;
	}
}

void Engine::mark_audit_heap_dirty() {
	if (audit_heap_dirty_) {
		return;
	}
	audit_heap_dirty_ = true;
	audit_heap_ = {};
}

void Engine::push_audit_entry(SplitSide &S) {
	if (audit_heap_dirty_ || sides.empty()) {
		return;
	}
	const std::ptrdiff_t diff = &S - sides.data();
	if (diff < 0 || size_t(diff) >= sides.size()) {
		return;
	}
	if (audit_heap_.size() > sides.size() * 4 + 64) {
		mark_audit_heap_dirty();
		return;
	}
	audit_heap_.push({ S.pred.next_audit_tick, int32_t(diff) });
}

void Engine::collect_due_audits(int64_t now, std::vector<int32_t> &due_sides) {
	due_sides.clear();
	if (sides.empty()) {
		return;
	}
	if (audit_heap_dirty_) {
		audit_heap_ = {};
		for (int32_t i = 0; i < int32_t(sides.size()); ++i) {
			audit_heap_.push({ sides[size_t(i)].pred.next_audit_tick, i });
		}
		audit_heap_dirty_ = false;
	}
	if (audit_heap_.empty() || audit_heap_.top().tick > now) {
		return;
	}
	while (!audit_heap_.empty() && audit_heap_.top().tick <= now) {
		const AuditEntry top = audit_heap_.top();
		audit_heap_.pop();
		if (top.side < 0 || size_t(top.side) >= sides.size()) {
			continue;
		}
		if (sides[size_t(top.side)].pred.next_audit_tick != top.tick) {
			continue;
		}
		if (std::find(due_sides.begin(), due_sides.end(), top.side) == due_sides.end()) {
			due_sides.push_back(top.side);
		}
	}
}

void Engine::schedule_next_audit(SplitSide &S, int64_t now) {
	int64_t iv = confidence_interval(S.pred.confidence, S.pred.pred_mode);
	if (det_cfg.equiv_on() && S.pred.visually_equiv && S.pred.pred_mode == PMODE_PACKED_FLOW) {
		if (S.pred.confidence >= CONF_HIGH) {
			iv = std::max(iv, confidence_interval(CONF_SUSTAINED, PMODE_PACKED_FLOW));
		} else if (S.pred.confidence >= CONF_LEARNING) {
			iv = std::max(iv, confidence_interval(CONF_HIGH, PMODE_PACKED_FLOW));
		}
	}
	const int64_t mod = std::max<int64_t>(1, iv / 4);
	const uint64_t h = (uint64_t(S.unit) * 2654435761ULL) ^ (uint64_t(S.side) * 40503ULL);
	const int64_t stagger = int64_t(h % uint64_t(mod));
	S.pred.next_audit_tick = now + iv + stagger;
	push_audit_entry(S);
}

void Engine::promote_confidence(SplitSide &S, int64_t now) {
	if (!det_cfg.verify_on()) {
		return;
	}
	if (S.pred.topo_gen != topo_gen_) {
		invalidate_side_confidence(S, now, VREASON_TOPOLOGY_CHANGE, false);
		S.pred.topo_gen = topo_gen_;
		return;
	}
	S.pred.consec_verified++;
	S.pred.last_verified_tick = now;
	const int state_pop = split_mask_popcount(S.pred.possible_states);
	if ((S.pred.pred_mode == PMODE_EMPTY || S.pred.pred_mode == PMODE_BLOCKED) &&
			S.pred.consec_verified >= 4 && S.pred.confidence >= CONF_STABLE) {
		S.pred.confidence = CONF_PROVEN_INACTIVE;
	} else if (state_pop > 1) {
		// Multiple plausible routing states remain: cap at CONF_LEARNING until synchronized.
		if (S.pred.confidence == CONF_UNKNOWN && S.pred.consec_verified >= 2) {
			S.pred.confidence = CONF_LEARNING;
		} else if (S.pred.confidence > CONF_LEARNING) {
			S.pred.confidence = CONF_LEARNING;
		}
	} else if (S.pred.confidence == CONF_UNKNOWN) {
		if (state_pop == 1 || S.pred.consec_verified >= 2) {
			S.pred.confidence = CONF_LEARNING;
		}
	} else if (S.pred.confidence == CONF_LEARNING && S.pred.consec_verified >= 3) {
		S.pred.confidence = CONF_STABLE;
	} else if (S.pred.confidence == CONF_STABLE && S.pred.consec_verified >= 6) {
		S.pred.confidence = CONF_HIGH;
	} else if (S.pred.confidence == CONF_HIGH && S.pred.consec_verified >= 10) {
		S.pred.confidence = CONF_SUSTAINED;
	}
	schedule_next_audit(S, now);
}

void Engine::invalidate_side_confidence(SplitSide &S, int64_t now, uint8_t reason, bool hard) {
	S.pred.last_verify_reason = reason;
	S.pred.consec_verified = 0;
	S.pred.topo_gen = topo_gen_;
	S.pred.visually_equiv = false;
	emit_diag(S, SDIAG_CONF_INVAL, now);
	if (hard) {
		S.pred.confidence = CONF_UNKNOWN;
		S.pred.possible_states = 0x0Fu;
		S.taught = false;
	} else if (S.pred.confidence > CONF_LEARNING) {
		S.pred.confidence = CONF_LEARNING;
	} else {
		S.pred.confidence = CONF_UNKNOWN;
	}
	S.pred.next_audit_tick = now;
	push_audit_entry(S);
}

bool Engine::localized_split_correction(int32_t side_idx, int src_half, int dst_out, uint64_t obs_uid, int64_t obs_tick,
		int64_t hold_until) {
	if (!det_cfg.local_on() || side_idx < 0 || size_t(side_idx) >= sides.size()) {
		return false;
	}
	SplitSide &S = sides[size_t(side_idx)];
	int32_t li = (src_half >= 0 && src_half <= 1) ? S.in_line[src_half] : -1;
	if (li < 0 && dst_out >= 0 && dst_out <= 1) {
		li = S.out_line[dst_out];
	}
	if (li < 0) {
		li = junction_line(side_idx, false);
	}
	if (li < 0) {
		return false;
	}

	const int64_t eff_hold_until = (hold_until >= 0) ? hold_until : obs_tick;
	const int64_t target = tick_;
	const int64_t min_held = tick_ - int64_t(ring_n_) + 1;
	int64_t t_bad = std::min(obs_tick, target);
	bool found_put_tick = false;
	int64_t found_pt = -1;
	if (obs_uid != 0) {
		for (int oh = 0; oh < 2; ++oh) {
			if (S.out_line[oh] < 0) {
				continue;
			}
			const int32_t idx = index_of(lines[size_t(S.out_line[oh])], obs_uid);
			if (idx >= 0) {
				const int64_t pt = lines[size_t(S.out_line[oh])].items[size_t(idx)].put_tick;
				if (pt >= 0 && (!found_put_tick || pt < found_pt)) {
					found_put_tick = true;
					found_pt = pt;
				}
			}
		}
	}
	if (found_put_tick) {
		if (found_pt < min_held) {
			emit_diag(S, SDIAG_PRED_WRONG, obs_tick);
			S.pred.last_verify_reason = VREASON_CONTRADICTION;
			S.pred.visually_equiv = false;
			S.pred.confidence = CONF_UNKNOWN;
			S.pred.consec_verified = 0;
			schedule_next_audit(S, obs_tick);
			return false;
		}
		t_bad = std::min(t_bad, found_pt);
	} else {
		t_bad = std::max(min_held, t_bad);
	}
	if (ring_n_ <= 0 || t_bad < min_held || t_bad > target || (target - t_bad + 1) > int64_t(ring_n_)) {
		emit_diag(S, SDIAG_PRED_WRONG, obs_tick);
		S.pred.last_verify_reason = VREASON_CONTRADICTION;
		S.pred.visually_equiv = false;
		S.pred.confidence = CONF_UNKNOWN;
		S.pred.consec_verified = 0;
		schedule_next_audit(S, obs_tick);
		return false;
	}

	// Large coupled splitter networks defer to the wire's batched per-component replay instead of
	// running unbatched single-item trial+rollback replays on every contradictory observation.
	if (comps_dirty_ || comp_.size() != lines.size() || smask_.size() != sides.size()) {
		make_comps();
	}
	if (size_t(li) < comp_.size()) {
		const int32_t c = comp_[size_t(li)];
		if (c >= 0 && size_t(c) < comp_lines_.size() && comp_lines_[size_t(c)].size() > MAX_LOCAL_CORRECT_COMP_LINES) {
			emit_diag(S, SDIAG_PRED_WRONG, obs_tick);
			S.pred.last_verify_reason = VREASON_CONTRADICTION;
			S.pred.topo_gen = topo_gen_;
			S.pred.visually_equiv = false;
			S.pred.confidence = CONF_UNKNOWN;
			S.pred.consec_verified = 0;
			schedule_next_audit(S, obs_tick);
			return false;
		}
	}

	const bool prev_scoped = scoped_on_;
	scoped_on_ = true;
	const bool scoped = scope_begin(li, t_bad);
	scoped_on_ = prev_scoped;

	rw_cause = scoped ? RW_SCOPED : RW_REPLAY;
	if (!rewind(int32_t(target - t_bad + 1))) {
		if (scoped) {
			scope_end(t_bad, target);
		}
		return false;
	}

	const bool push_fate = (dst_out >= 0 && dst_out <= 1 && obs_uid != 0);
	const bool push_hold = (!push_fate && dst_out < 0 && obs_uid != 0 && (src_half == 0 || src_half == 1));
	std::vector<Fate> prev_fates;
	if (push_fate) {
		SplitSide &S_cur = sides[size_t(side_idx)];
		for (const Fate &f : S_cur.fates) {
			if (f.uid == obs_uid) {
				prev_fates.push_back(f);
			}
		}
		S_cur.fates.erase(std::remove_if(S_cur.fates.begin(), S_cur.fates.end(), [&](const Fate &f) {
			return f.uid == obs_uid;
		}), S_cur.fates.end());
		Fate nf;
		nf.uid = obs_uid;
		nf.out = int8_t(dst_out & 1);
		nf.not_before = 0;
		nf.at = obs_tick;
		nf.expire = obs_tick + 2 * int64_t(window_);
		S_cur.fates.push_back(nf);
		schedule_fate(li, nf, false);
	} else if (push_hold) {
		SplitSide &S_cur = sides[size_t(side_idx)];
		Hold nh;
		nh.from = t_bad;
		nh.until = eff_hold_until;
		nh.front = obs_uid; // Front-specific hold: never front = 0.
		S_cur.holds[src_half].push_back(nh);
		if (S_cur.in_line[src_half] >= 0 && eff_hold_until < INT64_MAX) {
			wake_schedule(eff_hold_until + 1, S_cur.in_line[src_half]);
		}
	}

	step_to(target);
	if (scoped) {
		scope_end(t_bad, target);
	}

	SplitSide &S2 = sides[size_t(side_idx)];
	bool confirmed = false;
	if (obs_uid != 0) {
		if (push_fate) {
			const bool on_dst = (S2.out_line[dst_out] >= 0 &&
					index_of(lines[size_t(S2.out_line[dst_out])], obs_uid) >= 0);
			const bool on_in_or_wrong =
					(S2.in_line[0] >= 0 && index_of(lines[size_t(S2.in_line[0])], obs_uid) >= 0) ||
					(S2.in_line[1] >= 0 && index_of(lines[size_t(S2.in_line[1])], obs_uid) >= 0) ||
					(S2.out_line[1 - dst_out] >= 0 && index_of(lines[size_t(S2.out_line[1 - dst_out])], obs_uid) >= 0);
			bool uid_crossed_to_dst = false;
			const uint8_t hn = S2.pred.cross_hist_n;
			const uint8_t hstart = uint8_t((S2.pred.cross_hist_head + SplitPredState::CROSS_HIST_CAP - hn) %
					SplitPredState::CROSS_HIST_CAP);
			for (uint8_t hi = 0; hi < hn; ++hi) {
				const SplitCrossRec &cr = S2.pred.cross_hist[(hstart + hi) % SplitPredState::CROSS_HIST_CAP];
				if (cr.uid == obs_uid && cr.dst_out == dst_out && cr.tick >= t_bad && cr.tick <= target) {
					uid_crossed_to_dst = true;
					break;
				}
			}
			confirmed = on_dst || (uid_crossed_to_dst && !on_in_or_wrong);
			if (!confirmed) {
				S2.fates.erase(std::remove_if(S2.fates.begin(), S2.fates.end(), [&](const Fate &f) {
					return f.uid == obs_uid;
				}), S2.fates.end());
				for (const Fate &pf : prev_fates) {
					S2.fates.push_back(pf);
				}
			}
		} else if (push_hold) {
			const bool on_in = (S2.in_line[src_half] >= 0 &&
					index_of(lines[size_t(S2.in_line[src_half])], obs_uid) >= 0);
			bool on_out_early = false;
			bool on_out_after = false;
			for (int oh = 0; oh < 2; ++oh) {
				if (S2.out_line[oh] < 0) {
					continue;
				}
				const Line &OL = lines[size_t(S2.out_line[oh])];
				const int32_t idx = index_of(OL, obs_uid);
				if (idx >= 0) {
					if (OL.items[size_t(idx)].put_tick <= eff_hold_until) {
						on_out_early = true;
					} else {
						on_out_after = true;
					}
				}
			}
			confirmed = (on_in && !on_out_early) || (target > eff_hold_until && on_out_after && !on_out_early);
			if (!confirmed) {
				auto &hv = S2.holds[src_half];
				hv.erase(std::remove_if(hv.begin(), hv.end(), [&](const Hold &h) {
					return h.from == t_bad && h.until == eff_hold_until && h.front == obs_uid;
				}), hv.end());
			}
		}
	}

	if (!confirmed && (push_fate || push_hold)) {
		// Roll back all simulation side effects (items, side bits, ledgers, cross_hist) from the rejected fate/hold.
		const bool rb_prev_scoped = scoped_on_;
		scoped_on_ = true;
		const bool rb_scoped = scope_begin(li, t_bad);
		scoped_on_ = rb_prev_scoped;
		rw_cause = rb_scoped ? RW_SCOPED : RW_REPLAY;
		if (rewind(int32_t(target - t_bad + 1))) {
			step_to(target);
		}
		if (rb_scoped) {
			scope_end(t_bad, target);
		}
	}

	SplitSide &S2_fin = sides[size_t(side_idx)];
	emit_diag(S2_fin, SDIAG_PRED_WRONG, obs_tick);
	S2_fin.pred.last_verify_reason = VREASON_CONTRADICTION;
	S2_fin.pred.topo_gen = topo_gen_;
	S2_fin.pred.visually_equiv = false;
	S2_fin.pred.confidence = CONF_UNKNOWN;
	S2_fin.pred.consec_verified = 0;
	schedule_next_audit(S2_fin, obs_tick);
	return confirmed;
}

void Engine::build_splitter_diag_snapshot(std::vector<SplitDiagRow> &out) const {
	out.clear();
	out.reserve(sides.size());
	for (const SplitSide &S : sides) {
		SplitDiagRow r;
		r.unit = S.unit;
		r.side = S.side;
		r.in_key[0] = S.in_key[0];
		r.in_key[1] = S.in_key[1];
		r.out_key[0] = S.out_key[0];
		r.out_key[1] = S.out_key[1];
		r.pred_mode = S.pred.pred_mode;
		r.confidence = S.pred.confidence;
		r.possible_states = S.pred.possible_states;
		r.out_turn = S.out_turn;
		r.last_in = S.last_in;
		r.in_prio = S.in_prio;
		r.out_prio = S.out_prio;
		r.filter = S.filter;
		r.mode = S.mode;
		r.next_crossing_tick = S.pred.next_crossing_tick;
		r.last_verified_tick = S.pred.last_verified_tick;
		r.last_verify_reason = S.pred.last_verify_reason;
		r.last_diag_event = S.pred.last_diag_event;
		r.last_diag_tick = S.pred.last_diag_tick;
		r.pred_ok = S.pred.pred_ok;
		r.pred_bad = S.pred.pred_bad;
		r.checks_avoided = S.pred.checks_avoided;
		r.output_space[0] = S.pred.output_space[0];
		r.output_space[1] = S.pred.output_space[1];
		r.half_blocked_mask = S.pred.half_blocked_mask;
		r.visually_equiv = S.pred.visually_equiv;
		out.push_back(r);
	}
}

} // namespace lines_v2
