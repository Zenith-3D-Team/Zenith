// BeltLinesDrawNative GPU mode (--belt-v2-draw=gpu): incremental layered GPU tables
// (f3d_v2_items 512x1 = 8 KB/layer, f3d_v2_blocks 256x1 = 4 KB/layer, f3d_v2_lines, f3d_v2_geo),
// view-line scoped O(1) per-kind slot management, compact dense block slots, analytical
// keyframe-based back_hold & ease smoothing, native sliced LOD re-banding, float32 shader mirror
// (gpu_eval_slot), truth_points, and optional Band <= mv_max_band moving-kind MV buffers.
// GPL-3.0 like the rest of Zenith.

#include "belt_lines_draw_native.h"

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/texture2d_array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/typed_array.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>

using namespace godot;
using namespace lines_v2;

namespace {

constexpr int64_t REBASE_SPAN = 262144; // 2^18 ticks (~72 min at 60 UPS): exact ticks + 1/64 sub-tick in float32
constexpr int GPU_TEX_W = 1024;
constexpr int GPU_ITEMS_W = 512;  // 512 x 2 = 256 slots/layer = 16 KB/layer
constexpr int GPU_ITEMS_ROWS = 2;
constexpr int GPU_ITEMS_START = 8;
thread_local bool tls_in_gpu_worker = false;
constexpr int GPU_BLOCKS_W = 256; // 256 x 1 = 64 blocks/layer = 4 KB/layer
constexpr int GPU_BLOCKS_ROWS = 1;
constexpr int GPU_BLOCKS_START = 4;
constexpr int COMPACT_COOLDOWN = 120;
constexpr size_t BAND_SWEEP_NORMAL = 256;
constexpr size_t BAND_SWEEP_FAST = 4096;
constexpr double EASE_JUMP_CAP = 2.0 * double(GAP); // 128.0 (BLEND_FAR), the analytic path's single-tick blend cap

inline Ref<Image> make_table_image(const std::vector<float> &buf, int rows) {
	if (rows <= 0) {
		return Ref<Image>();
	}
	PackedByteArray bytes;
	bytes.resize(int64_t(GPU_TEX_W) * int64_t(rows) * 4 * 4);
	if (!buf.empty()) {
		std::memcpy(bytes.ptrw(), buf.data(), std::min(size_t(bytes.size()), buf.size() * sizeof(float)));
	}
	return Image::create_from_data(GPU_TEX_W, rows, false, Image::FORMAT_RGBAF, bytes);
}

static inline AABB grow_bounds_y(const AABB &raw, double gh_lo, double gh_hi) {
	if (!raw.has_volume() || (gh_lo == 0.0 && gh_hi == 0.0)) {
		return raw;
	}
	return AABB(raw.position + Vector3(0.0f, float(gh_lo), 0.0f), raw.size + Vector3(0.0f, float(gh_hi - gh_lo), 0.0f));
}

inline void v2_entry_at_f32(const float *p, int n, float t, float &out_blk, float &out_off) {
	if (n <= 0 || t < p[0]) {
		out_blk = -1.0f;
		out_off = 0.0f;
		return;
	}
	float blk = p[1];
	float off = p[2];
	if (n > 1 && p[3] <= t) {
		blk = p[4];
		off = p[5];
	}
	if (n > 2 && p[6] <= t) {
		blk = p[7];
		off = p[8];
	}
	if (n > 3 && p[9] <= t) {
		blk = p[10];
		off = p[11];
	}
	out_blk = blk;
	out_off = off;
}

inline void v2_block_place_f32(const float *bp, float t, float &out_line, float &out_place) {
	out_line = bp[0];
	const int n = int(bp[1] + 0.5f);
	if (n <= 0) {
		out_line = -1.0f;
		out_place = 0.0f;
		return;
	}
	float kt = bp[4];
	float kp = bp[5];
	float kv = bp[6];
	if (n > 1 && bp[7] <= t) {
		kt = bp[7];
		kp = bp[8];
		kv = bp[9];
	}
	if (n > 2 && bp[10] <= t) {
		kt = bp[10];
		kp = bp[11];
		kv = bp[12];
	}
	if (n > 3 && bp[13] <= t) {
		kt = bp[13];
		kp = bp[14];
		kv = bp[15];
	}
	out_place = t <= kt ? kp : kp + kv * (t - kt);
}

// (The analytic tables only, --belt-v2-gpu-smooth=analytic: their lines table holds BLEND_FAR for every line.)
// Matches v2_place_slot's integer-tick blend: evaluates v2_block_place_f32 at floor(clk) and floor(clk)+1.
inline void v2_block_drawn_place_f32(const float *bp, float clk, float &out_line, float &out_place) {
	const float t0_f = std::floor(clk);
	const float frac = clk - t0_f;
	float l0 = -1.0f, p0 = 0.0f;
	v2_block_place_f32(bp, t0_f, l0, p0);
	out_line = l0;
	out_place = p0;
	if (l0 < -0.5f || frac <= 0.0f) {
		return;
	}
	float l1 = -1.0f, p1 = 0.0f;
	v2_block_place_f32(bp, t0_f + 1.0f, l1, p1);
	if (int(l1 + 0.5f) == int(l0 + 0.5f) && std::fabs(p1 - p0) <= 128.0f) {
		out_place = p0 + (p1 - p0) * frac;
	}
}

inline uint64_t hash_f32_buf(const PackedFloat32Array &buf) {
	uint64_t hsh = 1469598103934665603ULL;
	const uint8_t *bytes = reinterpret_cast<const uint8_t *>(buf.ptr());
	const size_t words = size_t(buf.size()) * sizeof(float) / sizeof(uint64_t);
	for (size_t i = 0; i < words; ++i) {
		uint64_t w = 0;
		std::memcpy(&w, bytes + i * sizeof(uint64_t), sizeof(uint64_t));
		hsh = (hsh ^ w) * 1099511628211ULL;
		hsh ^= hsh >> 29;
	}
	return hsh;
}

inline uint64_t hash_mv_slot(int oi, const float *p) {
	uint64_t h = uint64_t(oi) * 0x9e3779b97f4a7c15ULL + 0xbf58476d1ce4e5b9ULL;
	uint64_t w[8];
	std::memcpy(w, p, sizeof(w));
	for (int i = 0; i < 8; ++i) {
		uint64_t x = w[i] ^ (uint64_t(i + 1) * 0x94d049bb133111ebULL);
		x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
		h ^= (x ^ (x >> 27));
	}
	return h ^ (h >> 31);
}

inline float aabb_volume(const AABB &a) {
	return std::max(a.size.x, 0.0f) * std::max(a.size.y, 0.0f) * std::max(a.size.z, 0.0f);
}

} // namespace

// ------------------------------------------------------------------ lifecycle & dirty tracking

void BeltLinesDrawNative::gpu_apply_start_headroom() {
	if (gpu_items_.pages == 0 && gpu_items_.top == 0) {
		// On real GPUs (max_layers >= 512), pre-allocate enough initial layer headroom to absorb
		// bus growth without synchronous multi-hundred-layer Texture2DArray rebuilds mid-walk.
		const int items_start = (gpu_max_layers_ >= 512) ? std::min(gpu_max_layers_, 1024) : GPU_ITEMS_START;
		gpu_items_.set_layout(GPU_ITEMS_W, GPU_ITEMS_ROWS, items_start);
	}
	if (gpu_blocks_.pages == 0 && gpu_blocks_.top == 0) {
		const int blocks_start = (gpu_max_layers_ >= 512) ? std::min(gpu_max_layers_, 256) : GPU_BLOCKS_START;
		gpu_blocks_.set_layout(GPU_BLOCKS_W, GPU_BLOCKS_ROWS, blocks_start);
	}
	gpu_items_.set_max_layers(gpu_max_layers_);
	gpu_blocks_.set_max_layers(gpu_max_layers_);
}

void BeltLinesDrawNative::gpu_reset() {
	gpu_reset_gen_++;
	gpu_items_.clear();
	gpu_blocks_.clear();
	gpu_apply_start_headroom();
	gpu_kinds_.clear();
	gpu_dirty_recs_.clear();
	gpu_dirty_blks_.clear();
	gpu_dead_recs_.clear();
	gpu_dead_blks_.clear();
	gpu_long_blks_.clear();
	gpu_blk_free_.clear();
	gpu_blk_top_ = 0;
	gpu_deferred_free_blk_slots_.clear();
	gpu_synth_blks_.clear();
	gpu_smooth_blks_.clear();
	gpu_future_recs_.clear();
	gpu_leaving_recs_.clear();
	gpu_s_blks_.clear();
	gpu_s_rcs_.clear();
	gpu_s_mv_tmp_.clear();
	gpu_base_ = INT64_MIN;
	gpu_last_drawn_ = 0.0;
	gpu_has_drawn_ = false;
	gpu_pruned_t0_ = INT64_MIN;
	gpu_geo_gen_sent_ = -1;
	gpu_geo_epoch_sent_ = -1;
	gpu_lines_drawn_.clear();
	gpu_line_dirty_tmp_.clear();
	gpu_last_force_full_ = false;
	gpu_truth_tbl_seeded_ = false;
	gpu_truth_tbl_reset_gen_ = -1;
	gpu_truth_tbl_relayouts_ = -1;
	gpu_truth_tbl_items_pages_ = 0;
	gpu_truth_tbl_blocks_pages_ = 0;
	if (!tls_in_gpu_worker) {
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		gpu_pipe_applied_ = false;
		gpu_presented_meta_ = StagedMeta();
		gpu_presented_snap_.reset();
		gpu_presented_gsnap_.reset();
		gpu_presented_drawn_mask_.clear();
		gpu_presented_tbl_.clear();
	}
	gpu_lines_buf_.clear();
	gpu_geo_buf_.clear();
	gpu_lines_count_ = 0;
	gpu_ghost_base_ = INT32_MAX;
	gpu_pts_start_ = 0;
	gpu_bounds_ = AABB();
	gpu_bounds_valid_ = false;
	gpu_line_bounds_.clear();
	gpu_band_cursor_ = 0;
	gpu_fast_sweep_rem_ = 0;
	gpu_band_clear_rem_ = 0;
	gpu_band_saw_nonzero_ = false;
	gpu_has_nonzero_band_ = false;
	gpu_mv_invalidate_all();
	gpu_prev_line_mod_gen_.clear();
	snap_evm_stamp_vec_.clear();
	snap_evm_stamp_ = 0;
	{
		std::lock_guard<std::mutex> fl(frame_stats_mx_);
		st_gpu_items_pages_dirty_ = 0;
		st_gpu_blocks_pages_dirty_ = 0;
		st_gpu_active_smooth_blks_ = 0;
		st_gpu_active_smooth_recs_ = 0;
		gpu_snapshot_table_stats_locked();
	}
}

void BeltLinesDrawNative::gpu_snapshot_table_stats_locked() {
	st_gpu_items_pages_ = gpu_items_.pages;
	st_gpu_items_rows_ = gpu_items_.rows;
	st_gpu_items_top_ = gpu_items_.top;
	st_gpu_blocks_pages_ = gpu_blocks_.pages;
	st_gpu_blocks_rows_ = gpu_blocks_.rows;
	st_gpu_blk_top_ = gpu_blk_top_;
	st_gpu_blk_free_ = int64_t(gpu_blk_free_.size());
	st_gpu_relayouts_ = gpu_items_.relayouts + gpu_blocks_.relayouts;
	int64_t fr = 0;
	for (const auto &kv : gpu_items_.free) {
		fr += int64_t(kv.first) * int64_t(kv.second.size());
	}
	st_gpu_items_free_slots_ = fr;
}

void BeltLinesDrawNative::gpu_mark_all_legacy_dirty_locked() {
	for (size_t i = 0; i < recs_.size(); ++i) {
		ItemRec &r = recs_[i];
		r.gpu_key = INT64_MIN;
		for (int c = 0; c < MAX_PILE; ++c) {
			r.gpu_slots[c] = -1;
		}
		for (int k = 0; k < HIST; ++k) {
			r.gpu_ref_blks[k] = -1;
			r.gpu_ref_gen[k] = 0;
		}
		r.gpu_synth_slot = -1;
		r.gpu_hold_start = -1.0e30;
		r.gpu_copies = 0;
		r.gpu_band = 0;
		r.gpu_dirty = 0;
		r.gpu_dead_queued = 0;
		r.gpu_leaving_queued = 0;
		if (r.live) {
			mark_gpu_rec_dirty(int32_t(i));
		}
	}
	for (size_t i = 0; i < blocks_.size(); ++i) {
		DBlock &b = blocks_[i];
		b.gpu_slot = -1;
		b.gpu_ref_cnt = 0;
		b.gpu_dirty = 0;
		b.gpu_dead_queued = 0;
		b.gpu_long = 0;
		b.gpu_smooth_queued = 0;
		b.gpu_packed_t = INT64_MIN;
		b.gpu_smooth_until = INT64_MIN;
		b.gpu_hold_start = -1.0e30;
		if (b.live) {
			mark_gpu_blk_dirty(int32_t(i));
		}
	}
}

void BeltLinesDrawNative::gpu_sync_fastpath_meta() {
	static const StringName sn_gpu_fastpath("gpu_fastpath");
	if (has_meta(sn_gpu_fastpath)) {
		const Variant v = get_meta(sn_gpu_fastpath);
		if (v.get_type() == Variant::BOOL) {
			gpu_fastpath_.store(bool(v), std::memory_order_release);
		}
	}
}

void BeltLinesDrawNative::gpu_mv_write_tombstone(float *dst) {
	dst[0] = 1.0f;
	dst[1] = 0.0f;
	dst[2] = 0.0f;
	dst[3] = 0.0f;
	dst[4] = 0.0f;
	dst[5] = 1.0f;
	dst[6] = 0.0f;
	dst[7] = -10000.0f;
	dst[8] = 0.0f;
	dst[9] = 0.0f;
	dst[10] = 1.0f;
	dst[11] = 0.0f;
	dst[12] = 0.0f;
	dst[13] = 0.0f;
	dst[14] = 0.0f;
	dst[15] = HIDE_CLOCK;
}

void BeltLinesDrawNative::gpu_mv_uid_reset(GpuKind &gk) {
	gk.mv_oi_to_slot.clear();
	gk.mv_oi_state.clear();
	gk.mv_free_oi_ready.clear();
	gk.mv_free_oi_pend.clear();
	gk.mv_new_oi_pend.clear();
	gk.mv_oi_top = 0;
	gk.mv_uid_active = false;
	if (!gk.mv_out_idx.empty()) {
		std::fill(gk.mv_out_idx.begin(), gk.mv_out_idx.end(), -1);
	}
}

void BeltLinesDrawNative::gpu_mv_uid_release_slot(GpuKind &gk, int32_t s) {
	if (s < 0 || size_t(s) >= gk.mv_out_idx.size()) {
		return;
	}
	const int32_t oi = gk.mv_out_idx[size_t(s)];
	gk.mv_out_idx[size_t(s)] = -1;
	if (!gk.mv_uid_active || oi < 0 || size_t(oi) >= gk.mv_oi_to_slot.size()) {
		return;
	}
	if (gk.mv_oi_to_slot[size_t(oi)] == s) {
		gk.mv_oi_to_slot[size_t(oi)] = -1;
		const uint8_t st = gk.mv_oi_state[size_t(oi)];
		if (st == 1 || st == 4) {
			gk.mv_oi_state[size_t(oi)] = 2; // keep hidden tombstone for this published frame
			gk.mv_free_oi_pend.push_back(oi);
		}
	}
}

int32_t BeltLinesDrawNative::gpu_mv_uid_alloc_oi(GpuKind &gk, int32_t s) {
	if (s < 0 || size_t(s) >= gk.mv_out_idx.size()) {
		return -1;
	}
	const int32_t existing = gk.mv_out_idx[size_t(s)];
	if (existing >= 0 && size_t(existing) < gk.mv_oi_to_slot.size()) {
		const uint8_t st = gk.mv_oi_state[size_t(existing)];
		if ((st == 1 || st == 4) && gk.mv_oi_to_slot[size_t(existing)] == s) {
			return existing;
		}
	}
	int32_t oi = -1;
	while (!gk.mv_free_oi_ready.empty()) {
		const int32_t cand = gk.mv_free_oi_ready.back();
		gk.mv_free_oi_ready.pop_back();
		if (cand >= 0 && cand < gk.mv_oi_top && size_t(cand) < gk.mv_oi_state.size() &&
				gk.mv_oi_state[size_t(cand)] == 3) {
			oi = cand;
			break;
		}
	}
	if (oi < 0) {
		oi = gk.mv_oi_top++;
		if (size_t(oi) >= gk.mv_oi_to_slot.size()) {
			const size_t new_sz = std::max<size_t>(size_t(oi) + 1, std::max<size_t>(256, gk.mv_oi_to_slot.size() * 2));
			gk.mv_oi_to_slot.resize(new_sz, -1);
			gk.mv_oi_state.resize(new_sz, 0);
		}
	}
	gk.mv_oi_to_slot[size_t(oi)] = s;
	gk.mv_oi_state[size_t(oi)] = 4; // newly allocated this frame (prev = curr)
	gk.mv_new_oi_pend.push_back(oi);
	gk.mv_out_idx[size_t(s)] = oi;
	return oi;
}

void BeltLinesDrawNative::gpu_mv_uid_promote_and_trim(GpuKind &gk) {
	for (int32_t oi : gk.mv_new_oi_pend) {
		if (oi >= 0 && size_t(oi) < gk.mv_oi_state.size() && gk.mv_oi_state[size_t(oi)] == 4) {
			gk.mv_oi_state[size_t(oi)] = 1;
		}
	}
	gk.mv_new_oi_pend.clear();
	for (int32_t oi : gk.mv_free_oi_pend) {
		if (oi >= 0 && size_t(oi) < gk.mv_oi_state.size() && gk.mv_oi_state[size_t(oi)] == 2) {
			if (oi < gk.mv_oi_top) {
				gk.mv_oi_state[size_t(oi)] = 3;
				gk.mv_free_oi_ready.push_back(oi);
			} else {
				gk.mv_oi_state[size_t(oi)] = 0;
			}
		}
	}
	gk.mv_free_oi_pend.clear();
	while (gk.mv_oi_top > 0) {
		const uint8_t st = gk.mv_oi_state[size_t(gk.mv_oi_top - 1)];
		if (st == 1 || st == 2 || st == 4) {
			break;
		}
		gk.mv_oi_state[size_t(gk.mv_oi_top - 1)] = 0;
		gk.mv_oi_top--;
	}
}

void BeltLinesDrawNative::gpu_mv_uid_build_prev(GpuKind &gk, const float *cur_buf, int cur_n, int cur_cap,
		const PackedFloat32Array &old_front, int prev_n, bool was_active) {
	const int64_t want_floats = int64_t(cur_cap) * STRIDE;
	if (gk.mv_prev_buf.size() != want_floats) {
		gk.mv_prev_buf.resize(want_floats);
	}
	if (cur_cap > 0) {
		float *pw = gk.mv_prev_buf.ptrw();
		const float *pr = old_front.ptr();
		const int64_t prev_floats = old_front.size();
		for (int32_t oi = 0; oi < cur_n; ++oi) {
			const size_t base_f = size_t(oi) * STRIDE;
			const uint8_t st_oi = (size_t(oi) < gk.mv_oi_state.size()) ? gk.mv_oi_state[size_t(oi)] : 0;
			if (st_oi == 1 && was_active && oi < prev_n && int64_t(base_f + STRIDE) <= prev_floats) {
				std::memcpy(pw + base_f, pr + base_f, sizeof(float) * STRIDE);
			} else {
				std::memcpy(pw + base_f, cur_buf + base_f, sizeof(float) * STRIDE);
			}
		}
		const int64_t rem = want_floats - int64_t(cur_n) * STRIDE;
		if (rem > 0) {
			std::memset(pw + size_t(cur_n) * STRIDE, 0, sizeof(float) * size_t(rem));
		}
	}
	gk.mv_prev_is_custom = true;
}

void BeltLinesDrawNative::gpu_mv_clear_kind_buf(GpuKind &gk, bool reset_oi) {
	gk.mv_active = false;
	gk.mv_n = 0;
	gk.mv_cap = 0;
	gk.mv_buf[0].clear();
	gk.mv_buf[1].clear();
	gk.mv_prev_buf.clear();
	gk.mv_prev_is_custom = false;
	gk.mv_last_chg = false;
	gk.mv_buf_presented = 0;
	gk.mv_buf_gen[0] = 0;
	gk.mv_buf_gen[1] = 0;
	gk.mv_layout_gen++;
	gk.mv_prev_written_slots.clear();
	gk.mv_sent_n = -1;
	gk.mv_hash_ok = false;
	gk.mv_prev_clk_rel = -1.0e30;
	gk.mv_layout_dirty = true;
	if (reset_oi) {
		gpu_mv_uid_reset(gk);
	}
}

void BeltLinesDrawNative::gpu_mv_invalidate_all(bool reset_oi) {
	gpu_mv_dirty_all_ = true;
	gpu_mv_bumped_blks_.clear();
	gpu_mv_bump_stamp_ = 1;
	for (GpuBlkSt &bst : gpu_blk_st_) {
		bst.mv_bumped_stamp = 0;
		bst.mv_watch_kinds.clear();
	}
	for (auto &kv : gpu_kinds_) {
		GpuKind &gk = kv.second;
		gk.mv_key = kv.first;
		gk.mv_blk_refs.clear();
		gk.mv_blk_dirty = false;
		gk.mv_full_recheck = true;
		gk.mv_layout_dirty = true;
		gk.mv_moving_slots.clear();
		gk.mv_dirty_slots.clear();
		gk.mv_next_wake_t0 = INT64_MAX;
		gk.mv_prev_t0 = INT64_MIN;
		gk.mv_prev_clk_rel = -1.0e30;
		gk.mv_static_has = false;
		gk.mv_static_bounds_dirty = false;
		gk.mv_prev_written_slots.clear();
		gk.mv_buf_gen[0] = 0;
		gk.mv_buf_gen[1] = 0;
		gk.mv_layout_gen++;
		std::fill(gk.mv_states.begin(), gk.mv_states.end(), GpuKind::MvSlotState());
		if (reset_oi || !gk.mv_uid_active) {
			gpu_mv_uid_reset(gk);
		}
	}
}

void BeltLinesDrawNative::gpu_mv_mark_slot_dirty(GpuKind &gk, int s) {
	if (s < 0) {
		return;
	}
	if (size_t(s) < gk.mv_states.size()) {
		GpuKind::MvSlotState &ms = gk.mv_states[size_t(s)];
		gpu_mv_set_slot_blk_watch(gk, s, -1);
		if (ms.state == 2) {
			gk.mv_static_bounds_dirty = true;
		}
		if (ms.state == 3 && ms.moving_pos >= 0 && size_t(ms.moving_pos) < gk.mv_moving_slots.size() &&
				gk.mv_moving_slots[size_t(ms.moving_pos)] == s) {
			const int32_t last_s = gk.mv_moving_slots.back();
			gk.mv_moving_slots[size_t(ms.moving_pos)] = last_s;
			if (last_s >= 0 && size_t(last_s) < gk.mv_states.size()) {
				gk.mv_states[size_t(last_s)].moving_pos = ms.moving_pos;
			}
			gk.mv_moving_slots.pop_back();
		}
		const uint8_t was_queued = ms.dirty_queued;
		ms = GpuKind::MvSlotState();
		ms.dirty_queued = 1;
		if (!was_queued) {
			gk.mv_dirty_slots.push_back(int32_t(s));
		}
	} else {
		gk.mv_full_recheck = true;
		gk.mv_layout_dirty = true;
	}
}

void BeltLinesDrawNative::gpu_mv_mark_blk_bumped(int32_t bi) {
	if (bi < 0 || size_t(bi) >= gpu_blk_st_.size()) {
		return;
	}
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	bst.mv_ver++;
	bst.mv_cache_t0 = INT64_MIN;
	if (!bst.mv_watch_kinds.empty() && bst.mv_bumped_stamp != gpu_mv_bump_stamp_) {
		bst.mv_bumped_stamp = gpu_mv_bump_stamp_;
		gpu_mv_bumped_blks_.push_back(bi);
	}
}

void BeltLinesDrawNative::gpu_mv_set_slot_blk_watch(GpuKind &gk, int slot, int32_t new_blk0) {
	if (slot < 0 || size_t(slot) >= gk.mv_states.size()) {
		return;
	}
	GpuKind::MvSlotState &ms = gk.mv_states[size_t(slot)];
	const int32_t old_blk0 = ms.blk0;
	if (old_blk0 == new_blk0) {
		return;
	}
	if (old_blk0 >= 0) {
		auto it = gk.mv_blk_refs.find(old_blk0);
		if (it != gk.mv_blk_refs.end()) {
			if (it->second <= 1) {
				gk.mv_blk_refs.erase(it);
				if (size_t(old_blk0) < gpu_blk_st_.size()) {
					std::vector<int64_t> &wk = gpu_blk_st_[size_t(old_blk0)].mv_watch_kinds;
					for (size_t i = 0; i < wk.size(); ++i) {
						if (wk[i] == gk.mv_key) {
							wk[i] = wk.back();
							wk.pop_back();
							break;
						}
					}
				}
			} else {
				it->second--;
			}
		}
	}
	ms.blk0 = new_blk0;
	if (new_blk0 >= 0) {
		uint32_t &cnt = gk.mv_blk_refs[new_blk0];
		cnt++;
		if (cnt == 1 && size_t(new_blk0) < gpu_blk_st_.size()) {
			gpu_blk_st_[size_t(new_blk0)].mv_watch_kinds.push_back(gk.mv_key);
		}
	}
}

void BeltLinesDrawNative::gpu_mv_clear_kind_watches(GpuKind &gk) {
	for (const auto &kv : gk.mv_blk_refs) {
		const int32_t bi = kv.first;
		if (bi >= 0 && size_t(bi) < gpu_blk_st_.size()) {
			std::vector<int64_t> &wk = gpu_blk_st_[size_t(bi)].mv_watch_kinds;
			for (size_t i = 0; i < wk.size(); ++i) {
				if (wk[i] == gk.mv_key) {
					wk[i] = wk.back();
					wk.pop_back();
					break;
				}
			}
		}
	}
	gk.mv_blk_refs.clear();
}

void BeltLinesDrawNative::set_gpu_mode(bool on) {
	gpu_sync_fastpath_meta();
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	sync_view_to_tables_locked();
	if (on == gpu_mode_.load(std::memory_order_acquire)) {
		return;
	}
	gpu_mode_.store(on, std::memory_order_release);
	{
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		gpu_reset();
		gpu_snap_reset();
	}
	if (gpu_legacy_on()) {
		clear_snap_locked();
		index_ok_ = false;
		drawn_key_ok_ = false;
		gpu_mark_all_legacy_dirty_locked();
	} else {
		for (size_t i = 0; i < recs_.size(); ++i) {
			ItemRec &r = recs_[i];
			r.gpu_key = INT64_MIN;
			for (int c = 0; c < MAX_PILE; ++c) {
				r.gpu_slots[c] = -1;
			}
			for (int k = 0; k < HIST; ++k) {
				r.gpu_ref_blks[k] = -1;
				r.gpu_ref_gen[k] = 0;
			}
			r.gpu_synth_slot = -1;
			r.gpu_hold_start = -1.0e30;
			r.gpu_copies = 0;
			r.gpu_band = 0;
			r.gpu_dirty = 0;
			r.gpu_dead_queued = 0;
			r.gpu_leaving_queued = 0;
		}
		for (size_t i = 0; i < blocks_.size(); ++i) {
			DBlock &b = blocks_[i];
			b.gpu_slot = -1;
			b.gpu_ref_cnt = 0;
			b.gpu_dirty = 0;
			b.gpu_dead_queued = 0;
			b.gpu_long = 0;
			b.gpu_smooth_queued = 0;
			b.gpu_packed_t = INT64_MIN;
			b.gpu_smooth_until = INT64_MIN;
			b.gpu_hold_start = -1.0e30;
		}
	}
	if (snap_on() && eng_) {
		refresh_geo();
		const int64_t ct = cap_tick_.load(std::memory_order_acquire);
		if (ct != INT64_MIN) {
			publish_snap_locked(ct);
		} else {
			publish_geo_locked();
		}
	}
}

void BeltLinesDrawNative::set_gpu_vars_all(bool on) {
	gpu_sync_fastpath_meta();
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	if (on == gpu_vars_all_.load(std::memory_order_acquire)) {
		return;
	}
	gpu_vars_all_.store(on, std::memory_order_release);
	if (is_gpu_mode()) {
		{
			std::lock_guard<std::mutex> glk(gpu_frame_mx_);
			gpu_reset();
			gpu_snap_reset();
		}
		if (gpu_legacy_on()) {
			gpu_mark_all_legacy_dirty_locked();
		}
	}
}

void BeltLinesDrawNative::set_gpu_tight_bounds(bool on) {
	gpu_sync_fastpath_meta();
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	if (on == gpu_tight_bounds_.load(std::memory_order_acquire)) {
		return;
	}
	gpu_tight_bounds_.store(on, std::memory_order_release);
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);
	for (auto &kv : gpu_kinds_) {
		kv.second.bounds_dirty = true;
		kv.second.bounds_valid = false;
		kv.second.sent_bounds = AABB();
		kv.second.meta_dirty = true;
	}
}

void BeltLinesDrawNative::set_gpu_snap(bool on) {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	if (on == gpu_snap_.load(std::memory_order_acquire)) {
		return;
	}
	const bool was_snap = snap_on();
	if (was_snap) {
		sync_view_to_tables_locked();
	}
	gpu_snap_.store(on, std::memory_order_release);
	const bool now_snap = snap_on();
	if (is_gpu_mode()) {
		{
			std::lock_guard<std::mutex> glk(gpu_frame_mx_);
			gpu_reset();
			gpu_snap_reset();
		}
		if (!now_snap) {
			clear_snap_locked();
			index_ok_ = false;
			drawn_key_ok_ = false;
			gpu_mark_all_legacy_dirty_locked();
		} else {
			sync_tables_to_view_locked();
			snap_drawn_key_ok_ = false;
			if (eng_) {
				refresh_geo();
				const int64_t ct = cap_tick_.load(std::memory_order_acquire);
				if (ct != INT64_MIN) {
					publish_snap_locked(ct);
				} else {
					publish_geo_locked();
				}
			}
		}
	}
}

void BeltLinesDrawNative::set_gpu_smooth_exact(bool on) {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	if (on == gpu_smooth_exact_.load(std::memory_order_acquire)) {
		return;
	}
	const bool was_snap = snap_on();
	if (was_snap) {
		sync_view_to_tables_locked();
	}
	gpu_smooth_exact_.store(on, std::memory_order_release);
	const bool now_snap = snap_on();
	if (is_gpu_mode()) {
		{
			std::lock_guard<std::mutex> glk(gpu_frame_mx_);
			gpu_reset();
			gpu_snap_reset();
		}
		if (!now_snap) {
			clear_snap_locked();
			index_ok_ = false;
			drawn_key_ok_ = false;
			gpu_mark_all_legacy_dirty_locked();
		} else {
			sync_tables_to_view_locked();
			snap_drawn_key_ok_ = false;
			if (eng_) {
				refresh_geo();
				const int64_t ct = cap_tick_.load(std::memory_order_acquire);
				if (ct != INT64_MIN) {
					publish_snap_locked(ct);
				} else {
					publish_geo_locked();
				}
			}
		}
	}
}

void BeltLinesDrawNative::mark_gpu_rec_dirty(int32_t idx) {
	if (idx < 0 || size_t(idx) >= recs_.size()) {
		return;
	}
	ItemRec &r = recs_[size_t(idx)];
	if (!r.gpu_dirty) {
		r.gpu_dirty = 1;
		gpu_dirty_recs_.push_back(idx);
	}
}

void BeltLinesDrawNative::mark_gpu_blk_dirty(int32_t idx) {
	if (idx < 0 || size_t(idx) >= blocks_.size()) {
		return;
	}
	DBlock &b = blocks_[size_t(idx)];
	if (!b.gpu_dirty) {
		b.gpu_dirty = 1;
		gpu_dirty_blks_.push_back(idx);
	}
}

void BeltLinesDrawNative::mark_gpu_kind_dirty(int32_t kind) {
	for (size_t i = 0; i < recs_.size(); ++i) {
		const ItemRec &r = recs_[i];
		if (!r.live || r.gpu_key == INT64_MIN) {
			continue;
		}
		bool hit = (r.kind == kind);
		for (size_t k = 0; !hit && k < r.hist.size(); ++k) {
			hit = (r.hist[k].blk >= 0 && r.hist[k].kind == kind);
		}
		if (hit) {
			mark_gpu_rec_dirty(int32_t(i));
		}
	}
}

// ------------------------------------------------------------------ view-line scoping & compact block slots

bool BeltLinesDrawNative::gpu_blk_line_drawn(const DBlock &b) const {
	return b.live && b.line >= 0 && size_t(b.line) < drawn_.size() && drawn_[size_t(b.line)] != 0;
}

bool BeltLinesDrawNative::gpu_blk_wants_slot(const DBlock &b) const {
	return b.live && !b.kf.empty() && (gpu_blk_line_drawn(b) || b.gpu_ref_cnt > 0);
}

bool BeltLinesDrawNative::gpu_rec_wants_slot(const ItemRec &r, int64_t t0) const {
	if (!r.live || r.hist.empty()) {
		return false;
	}
	const size_t nh = r.hist.size();
	size_t first_e = 0;
	while (first_e + 1 < nh && r.hist[first_e + 1].from <= t0) {
		first_e++;
	}
	for (size_t k = first_e; k < nh; ++k) {
		const int32_t bi = r.hist[k].blk;
		if (bi >= 0 && size_t(bi) < blocks_.size()) {
			const DBlock &b = blocks_[size_t(bi)];
			if (b.live && b.line >= 0 && size_t(b.line) < drawn_.size() && drawn_[size_t(b.line)] != 0) {
				return true;
			}
		}
	}
	return false;
}

int32_t BeltLinesDrawNative::gpu_alloc_blk_slot() {
	int32_t slot = -1;
	if (!gpu_blk_free_.empty()) {
		slot = gpu_blk_free_.back();
		gpu_blk_free_.pop_back();
	} else {
		slot = gpu_blk_top_++;
	}
	gpu_blocks_.grow(slot + 1);
	// This pool bypasses Records::alloc. Full uploads use top to distinguish
	// populated pages from unused headroom on startup, reset and growth.
	gpu_blocks_.top = gpu_blk_top_;
	return slot;
}

void BeltLinesDrawNative::gpu_write_blk_slot(int32_t slot, const float *tmp16) {
	if (slot < 0) {
		return;
	}
	gpu_blocks_.ensure_top(slot + 1);
	float *dst = &gpu_blocks_.data[size_t(slot) * beltn::FLOATS];
	if (std::memcmp(tmp16, dst, sizeof(float) * beltn::FLOATS) != 0) {
		std::memcpy(dst, tmp16, sizeof(float) * beltn::FLOATS);
		gpu_blocks_.mark(slot / gpu_blocks_.per_page);
	}
}

void BeltLinesDrawNative::gpu_release_blk_slot_raw(int32_t slot) {
	if (slot < 0) {
		return;
	}
	// Do not dirty a 4 KB GPU block page just to zero an unreferenced/dead slot:
	// no live item's active entry references it, and keeping gpu_blocks_.data unchanged
	// keeps our memcmp cache bit-exact with VRAM until this slot is reused.
	gpu_blk_free_.push_back(slot);
}

void BeltLinesDrawNative::gpu_free_blk_slot(int32_t bi) {
	if (bi < 0 || size_t(bi) >= blocks_.size()) {
		return;
	}
	DBlock &b = blocks_[size_t(bi)];
	if (b.gpu_slot >= 0) {
		gpu_release_blk_slot_raw(b.gpu_slot);
		b.gpu_slot = -1;
	}
	b.gpu_packed_t = INT64_MIN;
	b.gpu_smooth_until = INT64_MIN;
	b.gpu_hold_start = -1.0e30;
}

void BeltLinesDrawNative::gpu_defer_free_blk_slot(int32_t bi) {
	if (bi < 0 || size_t(bi) >= blocks_.size()) {
		return;
	}
	DBlock &b = blocks_[size_t(bi)];
	if (b.gpu_slot >= 0) {
		gpu_deferred_free_blk_slots_.push_back(b.gpu_slot);
		b.gpu_slot = -1;
	}
	b.gpu_packed_t = INT64_MIN;
}

int32_t BeltLinesDrawNative::gpu_ensure_blk_slot(int32_t bi, int64_t t0) {
	if (bi < 0 || size_t(bi) >= blocks_.size()) {
		return -1;
	}
	DBlock &b = blocks_[size_t(bi)];
	if (!b.live || b.kf.empty()) {
		return -1;
	}
	if (b.gpu_slot < 0) {
		b.gpu_slot = gpu_alloc_blk_slot();
		gpu_pack_blk_raw(bi, t0, back_hold_ || ease_on_);
	}
	return b.gpu_slot;
}

// ------------------------------------------------------------------ O(1) item slot allocator & compaction

void BeltLinesDrawNative::gpu_set_slot_line(GpuKind &gk, int local_slot, int32_t new_line) {
	if (local_slot < 0) {
		return;
	}
	if (size_t(local_slot) >= gk.slot_lines.size()) {
		gk.slot_lines.resize(std::max<size_t>(size_t(gk.cap), size_t(local_slot) + 1), -1);
	}
	const int32_t old_line = gk.slot_lines[size_t(local_slot)];
	if (old_line == new_line) {
		return;
	}
	if (old_line >= 0) {
		auto it = gk.line_counts.find(old_line);
		if (it != gk.line_counts.end()) {
			if (it->second <= 1) {
				gk.line_counts.erase(it);
			} else {
				it->second--;
			}
		}
	}
	gk.slot_lines[size_t(local_slot)] = new_line;
	if (new_line >= 0) {
		gk.line_counts[new_line]++;
	}
	gk.bounds_dirty = true;
}

int BeltLinesDrawNative::gpu_alloc_slot(GpuKind &gk, int32_t rec_idx, int8_t copy_idx) {
	int s = -1;
	while (!gk.free_slots.empty()) {
		const int cand = gk.free_slots.back();
		gk.free_slots.pop_back();
		if (cand >= 0 && cand < gk.top && gk.owners[size_t(cand)].rec < 0) {
			s = cand;
			break;
		}
	}
	bool relocated = false;
	if (s < 0) {
		if (gk.top >= gk.cap) {
			const int new_cap = gk.cap == 0 ? beltn::MIN_RUN : gk.cap * 2;
			const int new_base = gpu_items_.alloc(new_cap);
			if (gk.cap > 0) {
				if (gk.top > 0) {
					gpu_items_.copy(gk.base, new_base, gk.top);
				}
				gpu_items_.release(gk.base, gk.cap);
				relocated = true;
			}
			gk.base = new_base;
			gk.cap = new_cap;
			gk.owners.resize(size_t(new_cap));
			gk.slot_lines.resize(size_t(new_cap), -1);
			gk.mv_states.resize(size_t(new_cap));
			gk.mv_mats.resize(size_t(new_cap) * 16, 0.0f);
			gk.mv_pos.resize(size_t(new_cap) * 3, 0.0f);
			gk.mv_out_idx.resize(size_t(new_cap), -1);
			gk.meta_dirty = true;
		}
		s = gk.top++;
		gk.meta_dirty = true;
	}
	if (size_t(s) >= gk.slot_lines.size()) {
		gk.slot_lines.resize(std::max<size_t>(size_t(gk.cap), size_t(s) + 1), -1);
	}
	gpu_set_slot_line(gk, s, -1);
	gk.owners[size_t(s)] = { rec_idx, copy_idx };
	if (size_t(s) < gk.mv_states.size()) {
		const uint8_t keep_dq = gk.mv_states[size_t(s)].dirty_queued;
		gpu_mv_set_slot_blk_watch(gk, s, -1);
		gk.mv_states[size_t(s)] = GpuKind::MvSlotState();
		gk.mv_states[size_t(s)].dirty_queued = keep_dq;
	}
	if (size_t(s) < gk.mv_out_idx.size()) {
		gpu_mv_uid_release_slot(gk, s);
	}
	if (gpu_mv_fast_.load(std::memory_order_acquire)) {
		gpu_mv_mark_slot_dirty(gk, s);
		if (relocated) {
			gk.mv_layout_dirty = true;
		}
	} else {
		gk.mv_full_recheck = true;
		gk.mv_layout_dirty = true;
	}
	gk.used++;
	gk.bounds_dirty = true;
	return s;
}

void BeltLinesDrawNative::gpu_free_slot(GpuKind &gk, int local_slot) {
	if (local_slot < 0 || local_slot >= gk.cap || gk.owners[size_t(local_slot)].rec < 0) {
		return;
	}
	gpu_items_.hide(gk.base + local_slot);
	gpu_set_slot_line(gk, local_slot, -1);
	gk.owners[size_t(local_slot)] = { -1, 0 };
	const bool was_shown = size_t(local_slot) < gk.mv_out_idx.size() && gk.mv_out_idx[size_t(local_slot)] >= 0;
	gpu_mv_mark_slot_dirty(gk, local_slot);
	if (size_t(local_slot) < gk.mv_out_idx.size()) {
		gpu_mv_uid_release_slot(gk, local_slot);
	}
	if (was_shown) {
		gk.mv_layout_dirty = true;
	}
	gk.used--;
	gk.bounds_dirty = true;
	if (local_slot == gk.top - 1) {
		while (gk.top > 0 && gk.owners[size_t(gk.top - 1)].rec < 0) {
			gk.top--;
		}
		gk.meta_dirty = true;
	} else {
		gk.free_slots.push_back(local_slot);
	}
	if (gk.used <= 0 && gk.cap > 0) {
		gpu_mv_clear_kind_watches(gk);
		gpu_items_.release(gk.base, gk.cap);
		gk.base = 0;
		gk.cap = 0;
		gk.top = 0;
		gk.used = 0;
		gk.shrink_frames = 0;
		gk.owners.clear();
		gk.free_slots.clear();
		gk.slot_lines.clear();
		gk.line_counts.clear();
		gk.mv_buf[0].clear();
		gk.mv_buf[1].clear();
		gk.mv_prev_buf.clear();
		gk.mv_prev_is_custom = false;
		gk.mv_last_chg = false;
		gk.mv_buf_presented = 0;
		gk.mv_buf_gen[0] = 0;
		gk.mv_buf_gen[1] = 0;
		gk.mv_layout_gen++;
		gk.mv_prev_written_slots.clear();
		gk.mv_n = 0;
		gk.mv_cap = 0;
		gk.mv_states.clear();
		gk.mv_mats.clear();
		gk.mv_pos.clear();
		gpu_mv_uid_reset(gk);
		gk.mv_out_idx.clear();
		gk.mv_moving_slots.clear();
		gk.mv_blk_dirty = false;
		gk.mv_full_recheck = true;
		gk.mv_layout_dirty = true;
		gk.mv_next_wake_t0 = INT64_MAX;
		gk.mv_prev_t0 = INT64_MIN;
		gk.mv_prev_clk_rel = -1.0e30;
		gk.mv_static_has = false;
		gk.mv_static_bounds_dirty = false;
		gk.bounds = AABB();
		gk.sent_bounds = AABB();
		gk.bounds_valid = false;
		gk.bounds_dirty = true;
		gk.meta_dirty = true;
	}
}

void BeltLinesDrawNative::gpu_free_rec_slots(int32_t idx) {
	if (idx < 0 || size_t(idx) >= recs_.size()) {
		return;
	}
	ItemRec &r = recs_[size_t(idx)];
	// Release any held block refcounts (off-screen handoff blocks freed on next gpu_frame)
	for (int k = 0; k < HIST; ++k) {
		const int32_t bi = r.gpu_ref_blks[k];
		if (bi >= 0 && size_t(bi) < blocks_.size()) {
			DBlock &b = blocks_[size_t(bi)];
			if (b.gpu_gen == r.gpu_ref_gen[k] && b.gpu_ref_cnt > 0) {
				b.gpu_ref_cnt--;
				if (b.gpu_ref_cnt == 0 && b.gpu_slot >= 0 && !gpu_blk_line_drawn(b)) {
					mark_gpu_blk_dirty(bi);
				}
			}
		}
		r.gpu_ref_blks[k] = -1;
		r.gpu_ref_gen[k] = 0;
	}
	if (r.gpu_synth_slot >= 0) {
		gpu_deferred_free_blk_slots_.push_back(r.gpu_synth_slot);
		r.gpu_synth_slot = -1;
	}
	if (r.gpu_copies <= 0 || r.gpu_key == INT64_MIN) {
		r.gpu_copies = 0;
		r.gpu_key = INT64_MIN;
		return;
	}
	auto it = gpu_kinds_.find(r.gpu_key);
	if (it != gpu_kinds_.end()) {
		GpuKind &gk = it->second;
		for (int c = r.gpu_copies - 1; c >= 0; --c) {
			if (r.gpu_slots[c] >= 0) {
				gpu_free_slot(gk, r.gpu_slots[c]);
				r.gpu_slots[c] = -1;
			}
		}
	} else {
		for (int c = 0; c < MAX_PILE; ++c) {
			r.gpu_slots[c] = -1;
		}
	}
	r.gpu_copies = 0;
	r.gpu_key = INT64_MIN;
}

bool BeltLinesDrawNative::gpu_want_compact(const GpuKind &gk) const {
	if (gk.used <= 0 || gk.cap <= 0) {
		return false;
	}
	if (gpu_compact_tight_.load(std::memory_order_acquire)) {
		return (gk.top > 64 && gk.top > gk.used + gk.used / 4) ||
				(gk.cap > beltn::MIN_RUN && gk.used * 4 <= gk.cap);
	}
	return (gk.top > beltn::MIN_RUN && gk.top > gk.used * 2) ||
			(gk.cap > beltn::MIN_RUN && gk.used * 4 <= gk.cap);
}

AABB BeltLinesDrawNative::gpu_compute_kind_bounds(const GpuKind &gk, const EvalSnap *snap, float height) const {
	bool has_b = false;
	float bx0 = 0.0f, bx1 = 0.0f, bz0 = 0.0f, bz1 = 0.0f;
	auto acc_line = [&](int32_t li) {
		if (li < 0 || size_t(li) >= gpu_line_bounds_.size()) {
			return;
		}
		const LineBounds &lb = gpu_line_bounds_[size_t(li)];
		if (!lb.has) {
			return;
		}
		if (!has_b) {
			bx0 = lb.x0;
			bx1 = lb.x1;
			bz0 = lb.z0;
			bz1 = lb.z1;
			has_b = true;
		} else {
			bx0 = std::min(bx0, lb.x0);
			bx1 = std::max(bx1, lb.x1);
			bz0 = std::min(bz0, lb.z0);
			bz1 = std::max(bz1, lb.z1);
		}
	};
	if (!gk.line_counts.empty()) {
		for (const auto &kv : gk.line_counts) {
			if (kv.second > 0) {
				acc_line(kv.first);
			}
		}
	} else {
		for (int s = 0; s < gk.top; ++s) {
			const GpuSlotOwner &ow = gk.owners[size_t(s)];
			if (ow.rec < 0 || ow.copy != 0) {
				continue;
			}
			if (snap != nullptr) {
				if (size_t(ow.rec) >= gpu_rec_st_.size()) {
					continue;
				}
				const GpuRecSt &st = gpu_rec_st_[size_t(ow.rec)];
				if (!st.in_live) {
					continue;
				}
				if (st.gpu_line0 >= 0) {
					acc_line(st.gpu_line0);
				}
				if (st.smooth_active && st.sm.sh_line >= 0) {
					acc_line(st.sm.sh_line);
				}
				for (int k = 0; k < HIST; ++k) {
					const int32_t bi = st.ref_blks[k];
					if (bi >= 0 && size_t(bi) < snap->blocks.size()) {
						acc_line(snap->blocks[size_t(bi)].line);
					}
				}
				if (st.bound_blk >= 0 && size_t(st.bound_blk) < snap->blocks.size()) {
					acc_line(snap->blocks[size_t(st.bound_blk)].line);
				}
			} else {
				if (size_t(ow.rec) >= recs_.size()) {
					continue;
				}
				const ItemRec &r = recs_[size_t(ow.rec)];
				if (!r.live) {
					continue;
				}
				if (r.gpu_line0 >= 0) {
					acc_line(r.gpu_line0);
				}
				for (int k = 0; k < HIST; ++k) {
					const int32_t bi = r.gpu_ref_blks[k];
					if (bi >= 0 && size_t(bi) < blocks_.size()) {
						acc_line(blocks_[size_t(bi)].line);
					}
				}
			}
		}
	}
	if (!has_b) {
		return gpu_bounds_;
	}
	return AABB(Vector3(bx0, height - 1.0f, bz0), Vector3(std::max(bx1 - bx0, 0.1f), 4.0f, std::max(bz1 - bz0, 0.1f)));
}

void BeltLinesDrawNative::gpu_compact_kind(GpuKind &gk) {
	if (!gpu_want_compact(gk)) {
		gk.shrink_frames = 0;
		return;
	}
	int dst = 0;
	while (gk.top > gk.used) {
		while (gk.top > 0 && gk.owners[size_t(gk.top - 1)].rec < 0) {
			gk.top--;
		}
		if (gk.top <= gk.used) {
			break;
		}
		while (dst < gk.top && gk.owners[size_t(dst)].rec >= 0) {
			dst++;
		}
		if (dst >= gk.top) {
			break;
		}
		const int src = gk.top - 1;
		const GpuSlotOwner ow = gk.owners[size_t(src)];
		const int abs_src = gk.base + src;
		const int abs_dst = gk.base + dst;
		std::memcpy(&gpu_items_.data[size_t(abs_dst) * beltn::FLOATS],
				&gpu_items_.data[size_t(abs_src) * beltn::FLOATS],
				sizeof(float) * beltn::FLOATS);
		gpu_items_.mark(abs_dst / gpu_items_.per_page);
		gpu_items_.hide(abs_src);
		gk.owners[size_t(dst)] = ow;
		gk.owners[size_t(src)] = { -1, 0 };
		const int32_t src_line = size_t(src) < gk.slot_lines.size() ? gk.slot_lines[size_t(src)] : -1;
		gpu_set_slot_line(gk, src, -1);
		gpu_set_slot_line(gk, dst, src_line);
		if (size_t(dst) < gk.mv_states.size() && size_t(src) < gk.mv_states.size()) {
			gk.mv_states[size_t(dst)] = gk.mv_states[size_t(src)];
			gk.mv_states[size_t(src)] = GpuKind::MvSlotState();
			if (gk.mv_states[size_t(dst)].state == 3 && gk.mv_states[size_t(dst)].moving_pos >= 0 &&
					size_t(gk.mv_states[size_t(dst)].moving_pos) < gk.mv_moving_slots.size()) {
				gk.mv_moving_slots[size_t(gk.mv_states[size_t(dst)].moving_pos)] = dst;
			}
			std::memcpy(&gk.mv_mats[size_t(dst) * 16], &gk.mv_mats[size_t(src) * 16], sizeof(float) * 16);
			std::memcpy(&gk.mv_pos[size_t(dst) * 3], &gk.mv_pos[size_t(src) * 3], sizeof(float) * 3);
		}
		if (size_t(dst) < gk.mv_out_idx.size() && size_t(src) < gk.mv_out_idx.size()) {
			if (gk.mv_out_idx[size_t(dst)] >= 0) {
				gpu_mv_uid_release_slot(gk, dst);
			}
			const int32_t src_oi = gk.mv_out_idx[size_t(src)];
			gk.mv_out_idx[size_t(dst)] = src_oi;
			gk.mv_out_idx[size_t(src)] = -1;
			if (src_oi >= 0 && size_t(src_oi) < gk.mv_oi_to_slot.size() && gk.mv_oi_to_slot[size_t(src_oi)] == src) {
				gk.mv_oi_to_slot[size_t(src_oi)] = dst;
			}
		}
		gk.mv_prev_written_slots.clear();
		gk.mv_full_recheck = true;
		gk.mv_layout_dirty = true;
		gk.top--;
		ItemRec &r = recs_[size_t(ow.rec)];
		r.gpu_slots[ow.copy] = dst;
		if (ow.copy == 0) {
			for (int c = 1; c < r.gpu_copies; ++c) {
				const int sc = r.gpu_slots[c];
				if (sc >= 0) {
					const int abs_c = gk.base + sc;
					gpu_items_.data[size_t(abs_c) * beltn::FLOATS + 0] = float(dst - sc);
					gpu_items_.mark(abs_c / gpu_items_.per_page);
				}
			}
		} else {
			const int s0 = r.gpu_slots[0];
			gpu_items_.data[size_t(abs_dst) * beltn::FLOATS + 0] = float(s0 - dst);
			gpu_items_.mark(abs_dst / gpu_items_.per_page);
		}
		dst++;
	}
	gk.free_slots.clear();
	gk.meta_dirty = true;
	gk.shrink_frames = 0;
	if (gk.cap > beltn::MIN_RUN && gk.top * 4 <= gk.cap) {
		int new_cap = beltn::MIN_RUN;
		while (new_cap < gk.top * 2) {
			new_cap *= 2;
		}
		if (new_cap < gk.cap) {
			const int new_base = gpu_items_.alloc(new_cap);
			if (gk.top > 0) {
				gpu_items_.copy(gk.base, new_base, gk.top);
			}
			gpu_items_.release(gk.base, gk.cap);
			gk.base = new_base;
			gk.cap = new_cap;
			gk.owners.resize(size_t(new_cap));
			gk.slot_lines.resize(size_t(new_cap), -1);
			gk.mv_states.resize(size_t(new_cap));
			gk.mv_mats.resize(size_t(new_cap) * 16, 0.0f);
			gk.mv_pos.resize(size_t(new_cap) * 3, 0.0f);
			if (gk.mv_uid_active) {
				gk.mv_out_idx.resize(size_t(new_cap), -1);
			} else {
				gk.mv_out_idx.assign(size_t(new_cap), -1);
			}
			gk.mv_full_recheck = true;
			gk.mv_layout_dirty = true;
			gk.meta_dirty = true;
		}
	}
}

// ------------------------------------------------------------------ LOD re-banding

int BeltLinesDrawNative::gpu_target_band(const ItemRec &r, int64_t t0, int cur_band) const {
	if (!gpu_lod_split_) {
		return 0;
	}
	const Entry *e0 = entry_at(r, t0);
	const int32_t cur_kind = (e0 && e0->blk >= 0) ? e0->kind : r.kind;
	auto kit = kinds_.find(cur_kind);
	const bool turns = kit == kinds_.end() ? true : kit->second.turns;
	if (!turns) {
		return 0;
	}
	if (!e0 || e0->blk < 0 || size_t(e0->blk) >= blocks_.size()) {
		return cur_band >= 0 ? cur_band : 0;
	}
	const DBlock &b0 = blocks_[size_t(e0->blk)];
	if (b0.line < 0 || !eng_ || size_t(b0.line) >= eng_->lines.size()) {
		return cur_band >= 0 ? cur_band : 0;
	}
	const int32_t p0 = place_at(b0, t0) + e0->off;
	float x = 0.0f, z = 0.0f;
	bool hidden = false;
	point(b0.line, double(p0), x, z, hidden);
	const double dist = Vector3(x, height_, z).distance_to(gpu_lod_anchor_);
	return beltn::band_for_dist(int64_t(r.uid), dist, gpu_lod_d1_, gpu_lod_d2_, gpu_lod_jit_, cur_band);
}

void BeltLinesDrawNative::set_band_hyst(double h) {
	const double clamped = h < 0.0 ? 0.0 : h;
	if (std::fabs(beltn::band_hyst - clamped) > 1e-6) {
		beltn::band_hyst = clamped;
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			view_cfg_.lod_thresh_gen++;
		}
		gpu_lod_thresh_dirty_.store(true, std::memory_order_release);
	}
}

void BeltLinesDrawNative::set_band_readiness_active(bool on) {
	bool changed = false;
	{
		std::lock_guard<std::mutex> rl(gpu_ready_mx_);
		if (gpu_band_readiness_active_ != on) {
			gpu_band_readiness_active_ = on;
			changed = true;
			gpu_ready_gen_.fetch_add(1, std::memory_order_release);
		}
	}
	if (changed && on) {
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			view_cfg_.lod_thresh_gen++;
		}
		gpu_lod_thresh_dirty_.store(true, std::memory_order_release);
	}
}

void BeltLinesDrawNative::set_band_key_ready(int64_t key, bool ready) {
	bool changed = false;
	{
		std::lock_guard<std::mutex> rl(gpu_ready_mx_);
		if (!gpu_band_readiness_active_) {
			gpu_band_readiness_active_ = true;
			gpu_ready_gen_.fetch_add(1, std::memory_order_release);
		}
		if (ready) {
			changed = gpu_ready_band_keys_.insert(key).second;
		} else {
			changed = gpu_ready_band_keys_.erase(key) > 0;
		}
		if (changed) {
			gpu_ready_gen_.fetch_add(1, std::memory_order_release);
		}
	}
	if (changed && ready) {
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			view_cfg_.lod_thresh_gen++;
		}
		gpu_lod_thresh_dirty_.store(true, std::memory_order_release);
	}
}

void BeltLinesDrawNative::clear_band_ready_keys() {
	std::lock_guard<std::mutex> rl(gpu_ready_mx_);
	gpu_band_readiness_active_ = false;
	gpu_ready_band_keys_.clear();
	gpu_ready_gen_.fetch_add(1, std::memory_order_release);
}

void BeltLinesDrawNative::gpu_snapshot_ready_keys() {
	gpu_deferred_band_keys_tmp_.clear();
	if (!gpu_band_ready_guard_.load(std::memory_order_acquire)) {
		gpu_frame_ready_active_ = false;
		gpu_frame_ready_keys_.clear();
		gpu_frame_ready_gen_ = 0;
		return;
	}
	const uint64_t g = gpu_ready_gen_.load(std::memory_order_acquire);
	if (g == gpu_frame_ready_gen_) {
		return;
	}
	std::lock_guard<std::mutex> rl(gpu_ready_mx_);
	gpu_frame_ready_active_ = gpu_band_readiness_active_;
	if (gpu_frame_ready_active_) {
		gpu_frame_ready_keys_ = gpu_ready_band_keys_;
	} else {
		gpu_frame_ready_keys_.clear();
	}
	gpu_frame_ready_gen_ = gpu_ready_gen_.load(std::memory_order_acquire);
}

bool BeltLinesDrawNative::gpu_can_use_band_key(int64_t new_key, int64_t fallback_key, int cur_band) {
	if (!gpu_frame_ready_active_) {
		return true;
	}
	if (gpu_frame_ready_keys_.count(new_key) > 0) {
		return true;
	}
	if (cur_band >= 0) {
		if (gpu_frame_ready_keys_.count(fallback_key) > 0 || cur_band == 0) {
			gpu_deferred_band_keys_tmp_.insert(new_key);
			return false;
		}
		return true;
	}
	if (fallback_key != new_key) {
		gpu_deferred_band_keys_tmp_.insert(new_key);
		return false;
	}
	return true;
}

int BeltLinesDrawNative::gpu_sweep_bands(int64_t t0) {
	if (recs_.empty()) {
		return 0;
	}
	const bool anchor_moved = gpu_lod_anchor_.distance_squared_to(gpu_lod_anchor_last_) > 16.0;
	if (gpu_lod_thresh_dirty_.exchange(false, std::memory_order_acq_rel) || anchor_moved) {
		gpu_lod_anchor_last_ = gpu_lod_anchor_;
		gpu_fast_sweep_rem_ = recs_.size();
	}
	if (!gpu_lod_split_ && !gpu_has_nonzero_band_ && gpu_fast_sweep_rem_ == 0) {
		return 0;
	}
	const size_t n = recs_.size();
	size_t active_budget = gpu_fast_sweep_rem_ > 0 ? BAND_SWEEP_FAST : BAND_SWEEP_NORMAL;
	size_t max_scan = std::min(n, active_budget * 16);
	if (gpu_fast_sweep_rem_ > 0) {
		max_scan = std::min(n, std::max(active_budget, gpu_fast_sweep_rem_));
		if (max_scan > BAND_SWEEP_FAST * 4) {
			max_scan = BAND_SWEEP_FAST * 4;
		}
	}
	int migrated = 0;
	bool saw_nonzero = false;
	size_t active_seen = 0;
	size_t scanned = 0;
	for (; scanned < max_scan && active_seen < active_budget; ++scanned) {
		if (gpu_band_cursor_ >= n) {
			gpu_band_cursor_ = 0;
		}
		const size_t i = gpu_band_cursor_++;
		ItemRec &r = recs_[i];
		if (!r.live || r.gpu_key == INT64_MIN) {
			continue;
		}
		active_seen++;
		const int want = gpu_target_band(r, t0, int(r.gpu_band));
		if (want != 0) {
			saw_nonzero = true;
		}
		if (want != int(r.gpu_band)) {
			if (gpu_frame_ready_active_) {
				const Entry *e0 = entry_at(r, t0);
				const int32_t cur_kind = (e0 && e0->blk >= 0) ? e0->kind : r.kind;
				auto kit = kinds_.find(cur_kind);
				const KindInfo ki = kit == kinds_.end() ? KindInfo() : kit->second;
				const bool vars_all = gpu_vars_all_.load(std::memory_order_acquire);
				const int64_t var = (ki.variants > 1 && (want == 0 || vars_all)) ? beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) : 0;
				const int64_t new_key = int64_t(cur_kind) + var * VARIANT_STEP + int64_t(want) * BAND_STEP;
				if (new_key != r.gpu_key && !gpu_can_use_band_key(new_key, r.gpu_key, int(r.gpu_band))) {
					continue;
				}
			}
			r.gpu_band = int8_t(want);
			if (want != 0) {
				gpu_has_nonzero_band_ = true;
			}
			mark_gpu_rec_dirty(int32_t(i));
			migrated++;
		}
	}
	if (gpu_fast_sweep_rem_ > 0) {
		gpu_fast_sweep_rem_ = gpu_fast_sweep_rem_ > scanned ? (gpu_fast_sweep_rem_ - scanned) : 0;
	}
	if (!gpu_lod_split_ && scanned == n && !saw_nonzero) {
		gpu_has_nonzero_band_ = false;
	}
	return migrated;
}

// ------------------------------------------------------------------ analytical back_hold & ease

bool BeltLinesDrawNative::gpu_pack_smooth_kf(float *out16, int32_t line, float old_place, float prev_clk_rel,
		float clk_rel, float t0_f, double p_at_t0, double v_new, double speed, double &hold_start, double &out_t_end) {
	if (smooth_mode_ == SMOOTH_OFF) {
		hold_start = -1.0e30;
		return false;
	}
	const bool strict = (smooth_mode_ == SMOOTH_STRICT);
	const double eff_back_cap = eff_back_cap_val(smooth_mode_, back_cap_);
	const double eff_hold_ticks = eff_hold_ticks_val(smooth_mode_, back_hold_ticks_);
	const double eff_ease_snap = eff_ease_snap_val(smooth_mode_, ease_snap_);
	const float frac = clk_rel - t0_f;
	const double dt = std::max(0.0, double(clk_rel) - double(prev_clk_rel));
	const double p_true_now = p_at_t0 + v_new * double(frac);
	const double back = p_true_now - double(old_place);

	if (back_hold_ && back > 0.01 && back <= eff_back_cap) {
		if (strict && gpu_active_snap_ != nullptr &&
				snap_has_neighbor_conflict(*gpu_active_snap_, gpu_active_drawn_, line, p_true_now, double(old_place), true)) {
			hold_start = -1.0e30;
			return false;
		}
		if (hold_start < -1.0e20) {
			hold_start = double(prev_clk_rel);
		}
		const double t_hold = std::max(double(t0_f), hold_start + eff_hold_ticks);
		const double glide = std::max(back_glide_, 0.01);
		int n = 0;
		auto push_kf = [&](double kt, double kp, double kv) {
			if (n < GPU_KF) {
				out16[4 + n * 3 + 0] = float(kt);
				out16[4 + n * 3 + 1] = float(kp);
				out16[4 + n * 3 + 2] = float(kv);
				n++;
			}
		};
		std::memset(out16, 0, sizeof(float) * beltn::FLOATS);
		out16[0] = float(line);

		double cur_t = double(t0_f);
		double cur_p = double(old_place);
		const double gap_t0 = p_at_t0 - cur_p;

		if (back_slack_ > 0.0 && gap_t0 > back_slack_) {
			const double rate = std::max(glide - v_new, 0.01);
			const double dt_sl = (gap_t0 - back_slack_) / rate;
			const double t_sl = cur_t + dt_sl;
			if (t_sl >= t_hold) {
				const double t_meet = cur_t + gap_t0 / rate;
				const double p_meet = p_at_t0 + v_new * (t_meet - double(t0_f));
				push_kf(cur_t, cur_p, glide);
				push_kf(t_meet, p_meet, v_new);
				out_t_end = t_meet;
				out16[1] = float(n);
				st_back_held_.fetch_add(1, std::memory_order_relaxed);
				return true;
			}
			push_kf(cur_t, cur_p, glide);
			cur_p += glide * dt_sl;
			cur_t = t_sl;
		}

		const double p_true_cur = p_at_t0 + v_new * (cur_t - double(t0_f));
		if (v_new < -1e-6) {
			const double t_catch = cur_t + std::max(0.0, p_true_cur - cur_p) / (-v_new);
			if (t_catch <= t_hold) {
				push_kf(cur_t, cur_p, 0.0);
				push_kf(t_catch, cur_p, v_new);
				out_t_end = t_catch;
				out16[1] = float(n);
				st_back_held_.fetch_add(1, std::memory_order_relaxed);
				return true;
			}
		}
		const double p_true_hold = p_at_t0 + v_new * (t_hold - double(t0_f));
		const double rate = std::max(glide - v_new, 0.01);
		const double t_meet = t_hold + std::max(0.0, p_true_hold - cur_p) / rate;
		const double p_meet = p_at_t0 + v_new * (t_meet - double(t0_f));
		if (t_hold > cur_t + 1e-4) {
			push_kf(cur_t, cur_p, 0.0);
		}
		push_kf(t_hold, cur_p, glide);
		push_kf(t_meet, p_meet, v_new);
		out_t_end = t_meet;
		out16[1] = float(n);
		st_back_held_.fetch_add(1, std::memory_order_relaxed);
		return true;
	}

	hold_start = -1.0e30;
	const double fwd = double(old_place) - p_true_now;
	const double allow = 2.0 * speed * dt;
	const double fwd_cap = std::min(eff_ease_snap, EASE_JUMP_CAP);
	if (ease_on_ && speed > 0.0 && fwd > std::max(allow, 0.01)) {
		if (fwd > fwd_cap) {
			st_ease_snaps_.fetch_add(1, std::memory_order_relaxed);
			return false;
		}
		if (strict && gpu_active_snap_ != nullptr &&
				snap_has_neighbor_conflict(*gpu_active_snap_, gpu_active_drawn_, line, p_true_now, double(old_place) - allow, false, double(prev_clk_rel))) {
			st_ease_snaps_.fetch_add(1, std::memory_order_relaxed);
			return false;
		}
		const double rate = 2.0 * speed + v_new;
		if (rate <= 0.01) {
			st_ease_snaps_.fetch_add(1, std::memory_order_relaxed);
			return false;
		}
		const double p_true_prev = p_at_t0 + v_new * (double(prev_clk_rel) - double(t0_f));
		const double dt_catch = (double(old_place) - p_true_prev) / rate;
		if (dt_catch <= 0.0) {
			return false;
		}
		if (dt_catch > ease_ticks_) {
			st_ease_snaps_.fetch_add(1, std::memory_order_relaxed);
			return false;
		}
		const double t_catch = double(prev_clk_rel) + dt_catch;
		const double p_catch = p_at_t0 + v_new * (t_catch - double(t0_f));
		std::memset(out16, 0, sizeof(float) * beltn::FLOATS);
		out16[0] = float(line);
		out16[1] = 2.0f;
		if (double(prev_clk_rel) <= double(t0_f)) {
			const double p_ease_t0 = double(old_place) + 2.0 * speed * (double(prev_clk_rel) - double(t0_f));
			out16[4] = t0_f;
			out16[5] = float(p_ease_t0);
			out16[6] = float(-2.0 * speed);
		} else {
			// Same integer tick: anchor KF 0 at prev_clk_rel so v2_block_place(t0_f) clamps to old_place (zero backward step)
			out16[4] = prev_clk_rel;
			out16[5] = old_place;
			out16[6] = float(-2.0 * speed);
		}
		out16[7] = float(t_catch);
		out16[8] = float(p_catch);
		out16[9] = float(v_new);
		out_t_end = t_catch;
		st_eased_.fetch_add(1, std::memory_order_relaxed);
		return true;
	}
	return false;
}

// ------------------------------------------------------------------ table sync & rebase

void BeltLinesDrawNative::gpu_rebase(int64_t t0) {
	gpu_base_ = t0 - 64;
	// Clear any epoch-relative synthetic blocks & smooth timers (only release slots still owned by live recs)
	for (const GpuSynthBlk &sb : gpu_synth_blks_) {
		if (sb.rec >= 0 && size_t(sb.rec) < recs_.size() && recs_[size_t(sb.rec)].live && recs_[size_t(sb.rec)].gpu_synth_slot == sb.slot) {
			recs_[size_t(sb.rec)].gpu_synth_slot = -1;
			gpu_release_blk_slot_raw(sb.slot);
		}
	}
	gpu_synth_blks_.clear();
	gpu_smooth_blks_.clear();
	gpu_future_recs_.clear();
	for (size_t i = 0; i < blocks_.size(); ++i) {
		DBlock &b = blocks_[i];
		b.gpu_smooth_until = INT64_MIN;
		b.gpu_hold_start = -1.0e30;
		b.gpu_smooth_queued = 0;
		if (b.live && (b.gpu_slot >= 0 || gpu_blk_line_drawn(b))) {
			b.gpu_packed_t = INT64_MIN;
			mark_gpu_blk_dirty(int32_t(i));
		}
	}
	for (size_t i = 0; i < recs_.size(); ++i) {
		ItemRec &r = recs_[i];
		r.gpu_hold_start = -1.0e30;
		if (r.live && (r.gpu_key != INT64_MIN || gpu_rec_wants_slot(r, t0))) {
			mark_gpu_rec_dirty(int32_t(i));
		}
	}
}

void BeltLinesDrawNative::gpu_pack_blk_raw(int32_t bi, int64_t t0, bool allow_future_smooth) {
	DBlock &b = blocks_[size_t(bi)];
	if (b.gpu_slot < 0 || !b.live || b.kf.empty()) {
		return;
	}
	size_t act = 0;
	for (size_t k = 1; k < b.kf.size(); ++k) {
		if (b.kf[k].t <= t0) {
			act = k;
		} else {
			break;
		}
	}
	const size_t start = b.kf.size() > GPU_KF ? std::min(act, b.kf.size() - GPU_KF) : 0;
	const double speed = (b.line >= 0 && eng_ && size_t(b.line) < eng_->lines.size()) ? double(eng_->lines[size_t(b.line)].speed) : 0.0;

	float tmp[beltn::FLOATS] = {};
	tmp[0] = float(b.line);
	int out_n = 0;
	auto push_kf = [&](float kt, float kp, float kv) {
		if (out_n < GPU_KF) {
			tmp[4 + out_n * 3 + 0] = kt;
			tmp[4 + out_n * 3 + 1] = kp;
			tmp[4 + out_n * 3 + 2] = kv;
			out_n++;
		}
	};
	auto schedule_smooth = [&](int64_t wake_t0) {
		const int64_t wt = std::max(t0 + 1, wake_t0);
		if (b.gpu_smooth_until == INT64_MIN || wt < b.gpu_smooth_until) {
			b.gpu_smooth_until = wt;
		}
		if (!b.gpu_smooth_queued) {
			b.gpu_smooth_queued = 1;
			gpu_smooth_blks_.push_back(bi);
		}
	};
	b.gpu_smooth_until = INT64_MIN;

	if (!allow_future_smooth) {
		const size_t n = std::min<size_t>(b.kf.size() - start, GPU_KF);
		for (size_t k = 0; k < n; ++k) {
			push_kf(float(b.kf[start + k].t - gpu_base_), float(b.kf[start + k].p), float(b.kf[start + k].v));
		}
	} else {
		// Pack from `start`, analytically smoothing any future backward jump or forward snap in b.kf.
		// Invariant when back_hold_ is on: never emit a raw positive-velocity (kv > 0) keyframe.
		const double eff_bc = eff_back_cap_val(smooth_mode_, back_cap_);
		const double eff_ht = eff_hold_ticks_val(smooth_mode_, back_hold_ticks_);
		const double eff_es = eff_ease_snap_val(smooth_mode_, ease_snap_);
		const bool smooth_on_b = (smooth_mode_ != SMOOTH_OFF) && back_hold_;
		const bool ease_on_b = (smooth_mode_ != SMOOTH_OFF) && ease_on_;
		const double fwd_cap = std::min(eff_es, EASE_JUMP_CAP);
		const size_t n_avail = b.kf.size();
		auto emit_pos_v_hold = [&](size_t j_idx, int64_t t_anchor, double p_hold, double back_at_anchor, int32_t seg_v, bool check_replace_prev) {
			if (b.gpu_hold_start < -1.0e20) {
				b.gpu_hold_start = double(t_anchor - gpu_base_);
			}
			const float t_anchor_rel = float(t_anchor - gpu_base_);
			if (check_replace_prev && out_n > 0) {
				const float prev_kt = tmp[4 + (out_n - 1) * 3 + 0];
				const float prev_kp = tmp[4 + (out_n - 1) * 3 + 1];
				const float prev_kv = tmp[4 + (out_n - 1) * 3 + 2];
				if (prev_kt >= t_anchor_rel - 1e-4f) {
					tmp[4 + (out_n - 1) * 3 + 0] = t_anchor_rel;
					tmp[4 + (out_n - 1) * 3 + 1] = float(p_hold);
					tmp[4 + (out_n - 1) * 3 + 2] = 0.0f;
				} else if (prev_kv != 0.0f || std::fabs(double(prev_kp) - p_hold) > 1e-4) {
					push_kf(t_anchor_rel, float(p_hold), 0.0f);
				}
			} else {
				push_kf(t_anchor_rel, float(p_hold), 0.0f);
			}
			const int64_t ref_t = std::max(t_anchor, b.kf[j_idx].t);
			const int64_t t_seg_end = (j_idx + 1 < n_avail) ? b.kf[j_idx + 1].t : (ref_t + 1);
			const int64_t t_hold_end = gpu_base_ + int64_t(std::ceil(b.gpu_hold_start + eff_ht));
			const double rem_cap = std::max(0.0, eff_bc - back_at_anchor);
			const int64_t t_cap = ref_t + int64_t(std::floor(rem_cap / double(std::max<int32_t>(seg_v, 1)))) + 1;
			int64_t wake_t = std::min(t_seg_end, std::min(t_hold_end, t_cap));
			if (back_slack_ > 0.0) {
				const int64_t t_slack = (back_at_anchor >= back_slack_)
						? ref_t
						: (ref_t + int64_t(std::floor((back_slack_ - back_at_anchor) / double(std::max<int32_t>(seg_v, 1)))) + 1);
				wake_t = std::min(wake_t, t_slack);
			}
			const int64_t min_wake = std::max(t0 + 1, (t_anchor >= b.kf[j_idx].t) ? (t_anchor + 1) : b.kf[j_idx].t);
			wake_t = std::max(min_wake, wake_t);
			schedule_smooth(wake_t);
			st_back_held_.fetch_add(1, std::memory_order_relaxed);
		};
		for (size_t j = start; j < n_avail && out_n < GPU_KF; ++j) {
			const KF &cur = b.kf[j];
			if (j < act) {
				// Historical KF superseded by b.kf[act] (at <= t0): never emit raw kv > 0
				const float kv = (smooth_on_b && cur.v > 0) ? 0.0f : float(cur.v);
				push_kf(float(cur.t - gpu_base_), float(cur.p), kv);
				continue;
			}
			if (out_n == 0) {
				if (smooth_on_b && cur.v > 0) {
					const int64_t t_anchor = std::max(t0, cur.t);
					const double p_hold = double(place_at(b, t_anchor));
					emit_pos_v_hold(j, t_anchor, p_hold, 0.0, cur.v, false);
					break;
				}
				push_kf(float(cur.t - gpu_base_), float(cur.p), float(cur.v));
				continue;
			}
			// Check transition from previous packed KF to cur (at future tick cur.t > t0)
			if (cur.t > t0) {
				const float prev_kt = tmp[4 + (out_n - 1) * 3 + 0];
				const float prev_kp = tmp[4 + (out_n - 1) * 3 + 1];
				const float prev_kv = tmp[4 + (out_n - 1) * 3 + 2];
				const double t_prev_rel = double(cur.t - 1 - gpu_base_);
				const double p_prev = t_prev_rel <= double(prev_kt) ? double(prev_kp) : double(prev_kp) + double(prev_kv) * (t_prev_rel - double(prev_kt));
				const double p_next = double(cur.p);
				const double back = p_next - p_prev;
				const double fwd = p_prev - p_next;
				const bool is_back = smooth_on_b && back > 0.01 && back <= eff_bc;
				const bool is_fwd = !is_back && ease_on_b && speed > 0.0 && fwd > 2.0 * speed + 0.01 && fwd <= fwd_cap;
				if (is_back || is_fwd) {
					const bool has_next_1tick = (j + 1 < n_avail && b.kf[j + 1].t == cur.t + 1);
					// Multi-tick backward ramp (e.g. gap-opening +speed/tick) or unfollowed positive-velocity KF:
					// emit a single flat hold KF at cur.t - 1 and schedule ONE wakeup at min(next_kf_t, t_hold_end, t_cap)
					if (is_back && cur.v > 0 && !has_next_1tick) {
						emit_pos_v_hold(j, cur.t - 1, p_prev, back, cur.v, true);
						break;
					}
					// Determine real post-jump velocity (kf_update records a 1-tick spike at cur.t followed by real v at cur.t + 1)
					double v_after = double(cur.v);
					size_t consume_end = j;
					if (has_next_1tick) {
						v_after = double(b.kf[j + 1].v);
						consume_end = j + 1;
					} else if (v_after > 0.0 || (is_fwd && v_after < -speed)) {
						v_after = is_fwd ? -speed : 0.0;
						schedule_smooth(cur.t);
					}
					if (v_after > 0.0) {
						if (is_back) {
							emit_pos_v_hold(j, cur.t - 1, p_prev, back, std::max<int32_t>(cur.v, 1), true);
							break;
						}
						v_after = 0.0;
						schedule_smooth(consume_end == j ? cur.t : (cur.t + 1));
					}
					// Build smooth KFs starting at cur.t - 1
					float sm[beltn::FLOATS] = {};
					double hs = -1.0e30;
					double t_end = 0.0;
					const float t_pre = float(cur.t - 1 - gpu_base_);
					const double p_at_pre = p_next - v_after * 1.0; // true trajectory projected to cur.t - 1 -> at cur.t it equals p_next
					const bool ok = gpu_pack_smooth_kf(sm, b.line, float(p_prev), t_pre, t_pre + 1.0f, t_pre,
							p_at_pre, v_after, speed, hs, t_end);
					if (ok) {
						const int sm_n = int(sm[1] + 0.5f);
						// If t_pre == prev_kt (jump on the very next tick t0 + 1), we can replace KF 0 directly
						const int replace_idx = (out_n == 1 && cur.t == t0 + 1) ? 0 : out_n;
						if (replace_idx + sm_n <= GPU_KF) {
							out_n = replace_idx;
							for (int s = 0; s < sm_n; ++s) {
								push_kf(sm[4 + s * 3 + 0], sm[4 + s * 3 + 1], sm[4 + s * 3 + 2]);
							}
							if (is_back && b.gpu_hold_start < -1.0e20) {
								b.gpu_hold_start = hs;
							}
							const int64_t end_tick = gpu_base_ + int64_t(std::ceil(t_end));
							// If there are more future keyframes after consume_end, wake once smoothing finishes
							// or 1 tick before next kf (since v2_block_drawn_place_f32 blends [fk.t - 1, fk.t])
							if (consume_end + 1 < n_avail) {
								schedule_smooth(std::min(end_tick, b.kf[consume_end + 1].t - 1));
							}
							j = consume_end;
							break;
						}
						// Not enough room in the 4 KF slots yet: stop before this jump and wake at cur.t - 1
						schedule_smooth(cur.t - 1);
						break;
					}
				}
			}
			if (back_hold_ && cur.v > 0) {
				const int64_t t_anchor = std::max(t0, cur.t);
				const double p_hold = double(place_at(b, t_anchor));
				emit_pos_v_hold(j, t_anchor, p_hold, 0.0, cur.v, false);
				break;
			}
			push_kf(float(cur.t - gpu_base_), float(cur.p), float(cur.v));
		}
	}
	tmp[1] = float(out_n);
	b.gpu_packed_t = b.kf[start].t;
	gpu_write_blk_slot(b.gpu_slot, tmp);
	if (b.dead >= 0 && !b.gpu_dead_queued) {
		b.gpu_dead_queued = 1;
		gpu_dead_blks_.push_back(bi);
	}
	if (b.kf.size() > GPU_KF && !b.gpu_long) {
		b.gpu_long = 1;
		gpu_long_blks_.push_back(bi);
	}
}

void BeltLinesDrawNative::gpu_sync_blk(int32_t idx, int64_t t0, const GpuSnapPos *snap,
		float prev_clk_rel, float clk_rel, float t0_f) {
	DBlock &b = blocks_[size_t(idx)];
	b.gpu_dirty = 0;
	if (!b.live || b.kf.empty()) {
		gpu_free_blk_slot(idx);
		return;
	}
	if (!gpu_blk_wants_slot(b)) {
		gpu_free_blk_slot(idx);
		if (b.dead >= 0 && !b.gpu_dead_queued) {
			b.gpu_dead_queued = 1;
			gpu_dead_blks_.push_back(idx);
		}
		if (b.kf.size() > GPU_KF && !b.gpu_long) {
			b.gpu_long = 1;
			gpu_long_blks_.push_back(idx);
		}
		return;
	}
	if (b.gpu_slot < 0) {
		b.gpu_slot = gpu_alloc_blk_slot();
	}
	auto finish_blk_queues = [&]() {
		if (b.dead >= 0 && !b.gpu_dead_queued) {
			b.gpu_dead_queued = 1;
			gpu_dead_blks_.push_back(idx);
		}
		if (b.kf.size() > GPU_KF && !b.gpu_long) {
			b.gpu_long = 1;
			gpu_long_blks_.push_back(idx);
		}
	};
	auto schedule_smooth = [&](int64_t wake_t0) {
		const int64_t wt = std::max(t0 + 1, wake_t0);
		if (b.gpu_smooth_until == INT64_MIN || wt < b.gpu_smooth_until) {
			b.gpu_smooth_until = wt;
		}
		if (!b.gpu_smooth_queued) {
			b.gpu_smooth_queued = 1;
			gpu_smooth_blks_.push_back(idx);
		}
	};
	if (smooth_mode_ != SMOOTH_OFF && (back_hold_ || ease_on_) && snap != nullptr && snap->line == b.line) {
		const double eff_bc = eff_back_cap_val(smooth_mode_, back_cap_);
		const double eff_ht = eff_hold_ticks_val(smooth_mode_, back_hold_ticks_);
		const double eff_es = eff_ease_snap_val(smooth_mode_, ease_snap_);
		const double p_at_t0 = double(place_at(b, t0));
		const double p_at_t1 = double(place_at(b, t0 + 1));
		const double v_raw = p_at_t1 - p_at_t0;
		const double speed = (b.line >= 0 && eng_ && size_t(b.line) < eng_->lines.size()) ? double(eng_->lines[size_t(b.line)].speed) : 0.0;
		const double fwd_cap = std::min(eff_es, EASE_JUMP_CAP);
		// Find active KF at t0 to detect a 1-tick spike at t0 + 1 vs an ongoing multi-tick ramp
		size_t act = 0;
		for (size_t k = 1; k < b.kf.size(); ++k) {
			if (b.kf[k].t <= t0) {
				act = k;
			} else {
				break;
			}
		}
		const double gap_t0 = p_at_t0 - double(snap->place);
		const double gap_t1 = p_at_t1 - double(snap->place);
		const bool has_next_t1 = (act + 1 < b.kf.size() && b.kf[act + 1].t == t0 + 1);
		const bool is_one_tick_spike_next = has_next_t1 && (act + 2 < b.kf.size() && b.kf[act + 2].t == t0 + 2 && b.kf[act + 2].v <= 0);
		const bool is_one_tick_jump_next = has_next_t1 && (b.kf[act + 1].v <= 0);

		auto pos_v_wake = [&](double glide_rate) -> int64_t {
			int64_t t_seg_end = t0 + 1;
			int64_t cap_ref_t = t0;
			double cap_gap_ref = gap_t0;
			double seg_v = v_raw;
			if (has_next_t1 && b.kf[act + 1].v > 0) {
				t_seg_end = (act + 2 < b.kf.size()) ? b.kf[act + 2].t : (t0 + 2);
				cap_ref_t = t0 + 1;
				cap_gap_ref = gap_t1;
				seg_v = double(b.kf[act + 1].v);
			} else if (!has_next_t1) {
				t_seg_end = (act + 1 < b.kf.size()) ? b.kf[act + 1].t : (t0 + 1);
			} else {
				t_seg_end = t0 + 1;
			}
			int64_t wake_t = t_seg_end;
			if (glide_rate <= 0.0) {
				if (b.gpu_hold_start > -1.0e20) {
					const int64_t t_hold_end = gpu_base_ + int64_t(std::ceil(b.gpu_hold_start + eff_ht));
					if (t_hold_end > t0) {
						wake_t = std::min(wake_t, t_hold_end);
					}
				}
				const double rem_cap = std::max(0.0, eff_bc - cap_gap_ref);
				const int64_t t_cap = cap_ref_t + int64_t(std::floor(rem_cap / std::max(seg_v, 0.01))) + 1;
				wake_t = std::min(wake_t, t_cap);
				if (back_slack_ > 0.0 && b.gpu_hold_start > -1.0e20) {
					const int64_t t_slack = (cap_gap_ref >= back_slack_)
							? std::max(t0 + 1, cap_ref_t)
							: (cap_ref_t + int64_t(std::floor((back_slack_ - cap_gap_ref) / std::max(seg_v, 0.01))) + 1);
					wake_t = std::min(wake_t, t_slack);
				}
			} else if (seg_v > glide_rate + 1e-4) {
				const double rem_cap = std::max(0.0, eff_bc - cap_gap_ref);
				const int64_t t_cap = cap_ref_t + int64_t(std::floor(rem_cap / (seg_v - glide_rate))) + 1;
				wake_t = std::min(wake_t, t_cap);
			}
			return std::max(t0 + 1, wake_t);
		};

		// Positive-velocity backward ramp starting at t0 (gap_t0 <= 0.01, so gpu_pack_smooth_kf would return false):
		// NEVER clear b.gpu_hold_start or leak raw kv > 0; emit flat hold KF and schedule ONE wakeup.
		if (back_hold_ && v_raw > 0.01 && gap_t0 <= 0.01 && gap_t1 > 0.01 && gap_t1 <= eff_bc &&
				!(b.gpu_hold_start < -1.0e20 && (is_one_tick_spike_next || is_one_tick_jump_next))) {
			if (b.gpu_hold_start < -1.0e20) {
				b.gpu_hold_start = double(t0 - gpu_base_);
			}
			const double t_hold = b.gpu_hold_start + eff_ht;
			float tmp[beltn::FLOATS] = {};
			tmp[0] = float(b.line);
			tmp[1] = 1.0f;
			tmp[4] = t0_f;
			tmp[5] = snap->place;
			b.gpu_smooth_until = INT64_MIN;
			if (double(t0 - gpu_base_) < t_hold) {
				tmp[6] = 0.0f;
				schedule_smooth(pos_v_wake(0.0));
			} else {
				const double glide = std::min(v_raw, std::max(back_glide_, 0.01));
				tmp[6] = float(glide);
				schedule_smooth(t0 + 1);
			}
			b.gpu_packed_t = b.kf[act].t;
			gpu_write_blk_slot(b.gpu_slot, tmp);
			st_back_held_.fetch_add(1, std::memory_order_relaxed);
			finish_blk_queues();
			return;
		}

		const bool jump_at_next = has_next_t1 &&
				((back_hold_ && v_raw > 0.01 && v_raw <= eff_bc) ||
				(ease_on_ && speed > 0.0 && -v_raw > 2.0 * speed + 0.01 && -v_raw <= fwd_cap));
		// If the jump is at t0 + 1 and t0 itself did not jump relative to snap->place, let gpu_pack_blk_raw smooth t0 -> t0 + 1
		const bool jump_now_only = !jump_at_next || (p_at_t0 > double(snap->place) + 0.01) ||
				(double(snap->place) - p_at_t0 > std::max(2.0 * speed * std::max(0.0, double(clk_rel - prev_clk_rel)), 0.01));
		if (jump_now_only) {
			double v_eff = v_raw;
			bool pos_v_active = false;
			if (back_hold_ && v_eff > 0.0) {
				// Positive velocity means a spike at cap_tick_ or ongoing backward ramp: clamp to <= 0 and wake at segment end / cap / hold
				if (is_one_tick_spike_next) {
					v_eff = std::min(0.0, double(b.kf[act + 2].v));
				} else if (is_one_tick_jump_next) {
					v_eff = std::min(0.0, double(b.kf[act + 1].v));
				} else {
					v_eff = 0.0;
					pos_v_active = true;
				}
			}
			float tmp[beltn::FLOATS] = {};
			double t_end = 0.0;
			if (gpu_pack_smooth_kf(tmp, b.line, snap->place, prev_clk_rel, clk_rel, t0_f, p_at_t0, v_eff, speed, b.gpu_hold_start, t_end)) {
				int out_n = int(tmp[1] + 0.5f);
				const int64_t end_tick = gpu_base_ + int64_t(std::ceil(t_end));
				b.gpu_smooth_until = INT64_MIN;
				if (pos_v_active && back_hold_) {
					if (b.gpu_hold_start > -1.0e20) {
						const bool gliding_now = (double(t0 - gpu_base_) >= b.gpu_hold_start + eff_ht) ||
								(back_slack_ > 0.0 && gap_t0 > back_slack_);
						int64_t wt = pos_v_wake(gliding_now ? std::max(back_glide_, 0.01) : 0.0);
						if (gliding_now) {
							wt = std::min(wt, std::max(t0 + 1, end_tick));
						}
						if (back_slack_ > 0.0 && out_n >= 2 && tmp[6] > 0.0f && tmp[9] == 0.0f) {
							wt = std::min(wt, std::max(t0 + 1, gpu_base_ + int64_t(std::ceil(double(tmp[7])))));
						}
						schedule_smooth(wt);
					} else {
						schedule_smooth(std::max(t0 + 1, std::min(end_tick, pos_v_wake(0.0))));
					}
				} else {
					// Append future keyframes strictly after t_end if space allows; skip any fk already on (p_at_t0, v_eff)
					for (size_t k = act + 1; k < b.kf.size(); ++k) {
						const KF &fk = b.kf[k];
						if (fk.t <= t0) {
							continue;
						}
						if (std::fabs(double(fk.p) - (p_at_t0 + v_eff * double(fk.t - t0))) < 0.01 && std::fabs(double(fk.v) - v_eff) < 0.01) {
							continue;
						}
						if (fk.t > end_tick && out_n < GPU_KF && fk.v <= 0) {
							tmp[4 + out_n * 3 + 0] = float(fk.t - gpu_base_);
							tmp[4 + out_n * 3 + 1] = float(fk.p);
							tmp[4 + out_n * 3 + 2] = float(fk.v);
							out_n++;
						} else {
							schedule_smooth(std::min(end_tick, fk.t - 1));
							break;
						}
					}
				}
				tmp[1] = float(out_n);
				b.gpu_packed_t = b.kf[act].t;
				gpu_write_blk_slot(b.gpu_slot, tmp);
				finish_blk_queues();
				return;
			}
		}
	}
	b.gpu_hold_start = -1.0e30;
	gpu_pack_blk_raw(idx, t0, back_hold_ || ease_on_);
}

void BeltLinesDrawNative::gpu_sync_rec(int32_t idx, int64_t t0, const GpuSnapPos *snap,
		float prev_clk_rel, float clk_rel, float t0_f) {
	ItemRec &r = recs_[size_t(idx)];
	r.gpu_dirty = 0;
	if (!r.live || r.hist.empty()) {
		gpu_free_rec_slots(idx);
		return;
	}
	if (!gpu_rec_wants_slot(r, t0)) {
		gpu_free_rec_slots(idx);
		if (r.hist.back().blk < 0 && !r.gpu_dead_queued) {
			r.gpu_dead_queued = 1;
			gpu_dead_recs_.push_back(idx);
		}
		return;
	}
	// Build active history slice starting at active entry for t0 (no stale historical blocks or future material!)
	const size_t nh = r.hist.size();
	size_t first_e = 0;
	while (first_e + 1 < nh && r.hist[first_e + 1].from <= t0) {
		first_e++;
	}
	int32_t cur_kind = r.kind;
	int32_t cur_stack = r.stack;
	for (size_t k = first_e; k < nh; ++k) {
		if (r.hist[k].blk >= 0) {
			cur_kind = r.hist[k].kind;
			cur_stack = r.hist[k].stack;
			break;
		}
	}
	auto kit = kinds_.find(cur_kind);
	const KindInfo ki = kit == kinds_.end() ? KindInfo() : kit->second;
	const bool vars_all = gpu_vars_all_.load(std::memory_order_acquire);
	auto resolve_ready_band = [&](int want_b) -> int {
		int b = want_b;
		if (b != 0 && gpu_frame_ready_active_) {
			const int64_t var_b = (ki.variants > 1 && vars_all) ? beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) : 0;
			const int64_t var_0 = (ki.variants > 1) ? beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) : 0;
			const int64_t tgt_key = int64_t(cur_kind) + var_b * VARIANT_STEP + int64_t(b) * BAND_STEP;
			const int64_t b0_key = int64_t(cur_kind) + var_0 * VARIANT_STEP;
			if (!gpu_can_use_band_key(tgt_key, b0_key, -1)) {
				if (b == 2) {
					const int64_t b1_key = int64_t(cur_kind) + var_b * VARIANT_STEP + int64_t(1) * BAND_STEP;
					b = gpu_can_use_band_key(b1_key, b0_key, -1) ? 1 : 0;
				} else {
					b = 0;
				}
			}
		}
		return b;
	};
	if (r.gpu_key == INT64_MIN) {
		const int b = resolve_ready_band(gpu_target_band(r, t0, -1));
		r.gpu_band = int8_t(b);
		if (b != 0) {
			gpu_has_nonzero_band_ = true;
		}
	} else if (!ki.turns && r.gpu_band != 0) {
		r.gpu_band = 0;
	}
	int64_t var = (ki.variants > 1 && (r.gpu_band == 0 || vars_all)) ? beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) : 0;
	int64_t want_key = int64_t(cur_kind) + var * VARIANT_STEP + int64_t(r.gpu_band) * BAND_STEP;
	if (r.gpu_key != INT64_MIN && want_key != r.gpu_key && r.gpu_band != 0 && gpu_frame_ready_active_) {
		const int b = resolve_ready_band(int(r.gpu_band));
		if (b != int(r.gpu_band)) {
			r.gpu_band = int8_t(b);
			var = (ki.variants > 1 && (r.gpu_band == 0 || vars_all)) ? beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) : 0;
			want_key = int64_t(cur_kind) + var * VARIANT_STEP + int64_t(r.gpu_band) * BAND_STEP;
		}
	}
	const int copies = std::max(1, std::min(cur_stack, MAX_PILE));

	// Keep an existing unexpired synthetic block ONLY if the item stays in the same GpuKind (same primary slot)
	// and its final trajectory already matches the item's new block (e.g. consolidate() merged an equivalent block).
	int32_t old_synth_slot = r.gpu_synth_slot;
	r.gpu_synth_slot = -1;
	bool keep_old_synth = false;
	if (old_synth_slot >= 0 && (back_hold_ || ease_on_) && r.gpu_key == want_key && r.gpu_slots[0] >= 0) {
		const size_t nh0 = r.hist.size();
		size_t fe0 = 0;
		while (fe0 + 1 < nh0 && r.hist[fe0 + 1].from <= t0) {
			fe0++;
		}
		if (fe0 < nh0 && r.hist[fe0].from <= t0 && r.hist[fe0].blk >= 0 && size_t(r.hist[fe0].blk) < blocks_.size()) {
			const DBlock &b0 = blocks_[size_t(r.hist[fe0].blk)];
			const float *sp = &gpu_blocks_.data[size_t(old_synth_slot) * beltn::FLOATS];
			const int sn = int(sp[1] + 0.5f);
			if (b0.live && sn >= 2 && int32_t(sp[0] + 0.5f) == b0.line) {
				const float last_kt = sp[4 + (sn - 1) * 3 + 0];
				const float last_kp = sp[4 + (sn - 1) * 3 + 1];
				const float last_kv = sp[4 + (sn - 1) * 3 + 2];
				if (double(t0_f) < double(last_kt) + 1.0) {
					const double p_t0 = double(place_at(b0, t0)) + double(r.hist[fe0].off);
					const double v_it = std::min(0.0, double(place_at(b0, t0 + 1) - place_at(b0, t0)));
					const double p_at_end = p_t0 + v_it * (double(last_kt) - double(t0_f));
					if (std::fabs(p_at_end - double(last_kp)) < 0.5 && std::fabs(v_it - double(last_kv)) < 0.5) {
						keep_old_synth = true;
						r.gpu_synth_slot = old_synth_slot;
					}
				}
			}
		}
		if (!keep_old_synth) {
			gpu_release_blk_slot_raw(old_synth_slot);
		}
	} else if (old_synth_slot >= 0) {
		gpu_release_blk_slot_raw(old_synth_slot);
	}

	if (r.gpu_key != want_key) {
		gpu_free_rec_slots(idx);
	}
	GpuKind &gk = gpu_kinds_[want_key];
	gk.mv_key = want_key;
	const int old_copies = r.gpu_copies;
	if (old_copies > copies) {
		for (int c = old_copies - 1; c >= copies; --c) {
			if (r.gpu_slots[c] >= 0) {
				gpu_free_slot(gk, r.gpu_slots[c]);
				r.gpu_slots[c] = -1;
			}
		}
		r.gpu_copies = int8_t(copies);
	} else if (old_copies < copies) {
		for (int c = old_copies; c < copies; ++c) {
			r.gpu_slots[c] = gpu_alloc_slot(gk, idx, int8_t(c));
		}
		r.gpu_copies = int8_t(copies);
	}
	r.gpu_key = want_key;
	gk.bounds_dirty = true;

	r.gpu_line0 = -1;
	if (first_e < nh && r.hist[first_e].blk >= 0 && size_t(r.hist[first_e].blk) < blocks_.size()) {
		r.gpu_line0 = blocks_[size_t(r.hist[first_e].blk)].line;
	}

	int32_t new_ref_blks[HIST] = { -1, -1, -1, -1 };
	uint32_t new_ref_gen[HIST] = { 0, 0, 0, 0 };
	int out_entries = 0;
	float tmp[beltn::FLOATS] = {};

	auto emit_mat_hide_or_wake = [&](const Entry &ek) {
		if (out_entries < HIST) {
			tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
			tmp[out_entries * 3 + 1] = -1.0f;
			tmp[out_entries * 3 + 2] = 0.0f;
			out_entries++;
			gpu_future_recs_.push_back({ idx, ek.from });
		} else {
			gpu_future_recs_.push_back({ idx, ek.from - 1 });
		}
	};

	// Check if outlier item needs a temporary synthetic block slot for smooth back_hold / ease
	bool used_synth = false;
	if (keep_old_synth) {
		// Preserve existing primary slot's synthetic entry 0 & only refresh trailing future entries if needed
		const int s0_cur = r.gpu_slots[0];
		const float *prev_p = &gpu_items_.data[size_t(gk.base + s0_cur) * beltn::FLOATS];
		tmp[0] = prev_p[0];
		tmp[1] = float(r.gpu_synth_slot);
		tmp[2] = 0.0f;
		out_entries = 1;
		for (size_t k = first_e + 1; k < nh; ++k) {
			const Entry &ek = r.hist[k];
			if (ek.blk >= 0 && (ek.kind != cur_kind || ek.stack != cur_stack)) {
				emit_mat_hide_or_wake(ek);
				break;
			}
			if (out_entries >= HIST) {
				gpu_future_recs_.push_back({ idx, ek.from - 1 });
				break;
			}
			int32_t gslot = -1;
			if (ek.blk >= 0) {
				gslot = gpu_ensure_blk_slot(ek.blk, t0);
				if (gslot >= 0) {
					new_ref_blks[out_entries] = ek.blk;
					new_ref_gen[out_entries] = blocks_[size_t(ek.blk)].gpu_gen;
				}
			}
			tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
			tmp[out_entries * 3 + 1] = float(gslot);
			tmp[out_entries * 3 + 2] = float(ek.off);
			out_entries++;
		}
		used_synth = true;
	} else if ((back_hold_ || ease_on_) && first_e < nh && r.hist[first_e].from <= t0 && r.hist[first_e].blk >= 0) {
		const Entry &e0 = r.hist[first_e];
		const int32_t bi0 = e0.blk;
		if (size_t(bi0) < blocks_.size() && blocks_[size_t(bi0)].live) {
			const DBlock &b0 = blocks_[size_t(bi0)];
			const int32_t bslot0 = gpu_ensure_blk_slot(bi0, t0);
			if (bslot0 >= 0) {
				const float frac = clk_rel - t0_f;
				float l0_f = -1.0f, bp0 = 0.0f;
				v2_block_place_f32(&gpu_blocks_.data[size_t(bslot0) * beltn::FLOATS], t0_f, l0_f, bp0);
				const float p0_eval = bp0 + float(e0.off);
				float p_eval = p0_eval;
				// Check next tick (might be on e0 or on e1 if e1.from == t0 + 1 and same material/stack)
				const bool has_e1_next = (first_e + 1 < nh && r.hist[first_e + 1].from == t0 + 1 &&
						r.hist[first_e + 1].blk >= 0 &&
						r.hist[first_e + 1].kind == cur_kind && r.hist[first_e + 1].stack == cur_stack);
				float p1_eval = p0_eval;
				int32_t line1 = b0.line;
				if (has_e1_next) {
					const Entry &e1 = r.hist[first_e + 1];
					const int32_t bs1 = gpu_ensure_blk_slot(e1.blk, t0);
					if (bs1 >= 0) {
						float l1_f = -1.0f, bp1 = 0.0f;
						v2_block_place_f32(&gpu_blocks_.data[size_t(bs1) * beltn::FLOATS], t0_f + 1.0f, l1_f, bp1);
						line1 = int32_t(l1_f + 0.5f);
						p1_eval = bp1 + float(e1.off);
					}
				} else {
					float l1_f = -1.0f, bp1 = 0.0f;
					v2_block_place_f32(&gpu_blocks_.data[size_t(bslot0) * beltn::FLOATS], t0_f + 1.0f, l1_f, bp1);
					p1_eval = bp1 + float(e0.off);
				}
				if (line1 == b0.line && std::fabs(p1_eval - p0_eval) <= 128.0f) {
					p_eval = p0_eval + (p1_eval - p0_eval) * frac;
				}
				const double speed = (b0.line >= 0 && eng_ && size_t(b0.line) < eng_->lines.size()) ? double(eng_->lines[size_t(b0.line)].speed) : 0.0;
				const double dt = std::max(0.0, double(clk_rel) - double(prev_clk_rel));

				// Case 1: item's evaluated position at clk_rel STILL jumps relative to snap->place (outlier item)
				const double fwd_cap = std::min(ease_snap_, EASE_JUMP_CAP);
				bool need_synth_now = false;
				if (snap != nullptr && snap->line == b0.line) {
					const double back = double(p_eval) - double(snap->place);
					const double fwd = double(snap->place) - double(p_eval);
					need_synth_now = (back_hold_ && back > 0.05 && back <= back_cap_) ||
							(ease_on_ && speed > 0.0 && fwd > std::max(2.0 * speed * dt, 0.05) && fwd <= fwd_cap);
				} else {
					r.gpu_hold_start = -1.0e30;
				}
				// Case 2: same-line transition e0 -> e1 at t0 + 1 jumps relative to p0_eval
				bool need_synth_next = false;
				if (!need_synth_now && has_e1_next && line1 == b0.line) {
					const double back1 = double(p1_eval) - double(p0_eval);
					const double fwd1 = double(p0_eval) - double(p1_eval);
					need_synth_next = (back_hold_ && back1 > 0.05 && back1 <= back_cap_) ||
							(ease_on_ && speed > 0.0 && fwd1 > 2.0 * speed + 0.05 && fwd1 <= fwd_cap);
				}
				if (need_synth_now || need_synth_next) {
					float sm[beltn::FLOATS] = {};
					double t_end = 0.0;
					bool ok = false;
					int64_t next_from_after = INT64_MAX;
					size_t after_idx = first_e + 1;
					if (need_synth_now) {
						// Preserve active hold_start when an item leaves a held block on the SAME line (e.g. consolidate())
						if (r.gpu_hold_start < -1.0e20) {
							for (int k = HIST - 1; k >= 0; --k) {
								const int32_t old_bi = r.gpu_ref_blks[k];
								if (old_bi >= 0 && size_t(old_bi) < blocks_.size()) {
									const DBlock &ob = blocks_[size_t(old_bi)];
									if (ob.gpu_gen == r.gpu_ref_gen[k] && ob.line == b0.line && ob.gpu_hold_start > -1.0e20) {
										r.gpu_hold_start = ob.gpu_hold_start;
										break;
									}
								}
							}
						}
						// Smooth from snap->place onto e0's true trajectory
						double p_t0 = double(place_at(b0, t0)) + double(e0.off);
						double v_it = std::min(0.0, double(place_at(b0, t0 + 1) - place_at(b0, t0)));
						ok = gpu_pack_smooth_kf(sm, b0.line, snap->place, prev_clk_rel, clk_rel, t0_f,
								p_t0, v_it, speed, r.gpu_hold_start, t_end);
						if (first_e + 1 < nh) {
							next_from_after = r.hist[first_e + 1].from;
						}
					} else {
						// Smooth e0 -> e1 transition starting at t0_f from p0_eval onto e1's true trajectory at t0 + 1
						const Entry &e1 = r.hist[first_e + 1];
						const DBlock &b1 = blocks_[size_t(e1.blk)];
						const double p1_true = double(place_at(b1, t0 + 1)) + double(e1.off);
						const double v1 = std::min(0.0, double(place_at(b1, t0 + 2) - place_at(b1, t0 + 1)));
						const double p_at_t0_proj = p1_true - v1 * 1.0;
						ok = gpu_pack_smooth_kf(sm, b0.line, p0_eval, t0_f, t0_f + 1.0f, t0_f,
								p_at_t0_proj, v1, speed, r.gpu_hold_start, t_end);
						after_idx = first_e + 2;
						if (after_idx < nh) {
							next_from_after = r.hist[after_idx].from;
						}
					}
					if (ok) {
						const int32_t sslot = gpu_alloc_blk_slot();
						gpu_write_blk_slot(sslot, sm);
						r.gpu_synth_slot = sslot;
						// Expire 2 ticks after ceil(t_end) so prev_clk_rel is strictly past t_end on expiry (no re-hold!)
						int64_t expire_t0 = std::max(t0 + 2, gpu_base_ + int64_t(std::ceil(t_end)) + 2);
						if (next_from_after < expire_t0) {
							expire_t0 = std::max(t0 + 1, next_from_after);
						}
						gpu_synth_blks_.push_back({ sslot, idx, expire_t0 });
						tmp[0] = t0_f;
						tmp[1] = float(sslot);
						tmp[2] = 0.0f;
						out_entries = 1;
						for (size_t k = after_idx; k < nh; ++k) {
							const Entry &ek = r.hist[k];
							if (ek.blk >= 0 && (ek.kind != cur_kind || ek.stack != cur_stack)) {
								emit_mat_hide_or_wake(ek);
								break;
							}
							if (out_entries >= HIST) {
								gpu_future_recs_.push_back({ idx, ek.from - 1 });
								break;
							}
							int32_t gslot = -1;
							if (ek.blk >= 0) {
								gslot = gpu_ensure_blk_slot(ek.blk, t0);
								if (gslot >= 0) {
									new_ref_blks[out_entries] = ek.blk;
									new_ref_gen[out_entries] = blocks_[size_t(ek.blk)].gpu_gen;
								}
							}
							tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
							tmp[out_entries * 3 + 1] = float(gslot);
							tmp[out_entries * 3 + 2] = float(ek.off);
							out_entries++;
						}
						used_synth = true;
					}
				}
			}
		}
	}

	if (!used_synth) {
		r.gpu_hold_start = -1.0e30;
		for (size_t k = first_e; k < nh; ++k) {
			const Entry &ek = r.hist[k];
			if (k > first_e && ek.blk >= 0 && (ek.kind != cur_kind || ek.stack != cur_stack)) {
				emit_mat_hide_or_wake(ek);
				break;
			}
			if (out_entries >= HIST) {
				gpu_future_recs_.push_back({ idx, ek.from - 1 });
				break;
			}
			// Detect future same-line jump at ek.from >= t0 + 2: stop before ek and wake at ek.from - 1
			if ((back_hold_ || ease_on_) && out_entries > 0 && ek.from >= t0 + 2 && ek.blk >= 0) {
				const Entry &ep = r.hist[k - 1];
				if (ep.blk >= 0 && size_t(ep.blk) < blocks_.size() && size_t(ek.blk) < blocks_.size()) {
					const DBlock &bp = blocks_[size_t(ep.blk)];
					const DBlock &bn = blocks_[size_t(ek.blk)];
					if (bp.live && bn.live && bp.line == bn.line) {
						const double p_prev = double(place_at(bp, ek.from - 1)) + double(ep.off);
						const double p_next = double(place_at(bn, ek.from)) + double(ek.off);
						const double speed = (bp.line >= 0 && eng_ && size_t(bp.line) < eng_->lines.size()) ? double(eng_->lines[size_t(bp.line)].speed) : 0.0;
						const double fwd_cap = std::min(ease_snap_, EASE_JUMP_CAP);
						const bool jump_b = back_hold_ && (p_next - p_prev) > 0.05 && (p_next - p_prev) <= back_cap_;
						const bool jump_f = ease_on_ && speed > 0.0 && (p_prev - p_next) > 2.0 * speed + 0.05 && (p_prev - p_next) <= fwd_cap;
						if (jump_b || jump_f) {
							gpu_future_recs_.push_back({ idx, ek.from - 1 });
							break;
						}
					}
				}
			}
			int32_t gslot = -1;
			if (ek.blk >= 0) {
				gslot = gpu_ensure_blk_slot(ek.blk, t0);
				if (gslot >= 0) {
					new_ref_blks[out_entries] = ek.blk;
					new_ref_gen[out_entries] = blocks_[size_t(ek.blk)].gpu_gen;
				}
			}
			tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
			tmp[out_entries * 3 + 1] = float(gslot);
			tmp[out_entries * 3 + 2] = float(ek.off);
			out_entries++;
		}
	}

	// Update block refcounts (increment new first, then decrement old)
	for (int k = 0; k < HIST; ++k) {
		if (new_ref_blks[k] >= 0) {
			blocks_[size_t(new_ref_blks[k])].gpu_ref_cnt++;
		}
	}
	for (int k = 0; k < HIST; ++k) {
		const int32_t old_bi = r.gpu_ref_blks[k];
		if (old_bi >= 0 && size_t(old_bi) < blocks_.size()) {
			DBlock &ob = blocks_[size_t(old_bi)];
			if (ob.gpu_gen == r.gpu_ref_gen[k] && ob.gpu_ref_cnt > 0) {
				ob.gpu_ref_cnt--;
				if (ob.gpu_ref_cnt == 0 && ob.gpu_slot >= 0 && !gpu_blk_line_drawn(ob)) {
					mark_gpu_blk_dirty(old_bi);
				}
			}
		}
		r.gpu_ref_blks[k] = new_ref_blks[k];
		r.gpu_ref_gen[k] = new_ref_gen[k];
	}

	// Finalize primary slot texel 3 and write with bit-exact memcmp guard
	const float yaw_unit = float(double(beltn::posmod(int64_t(beltn::hash_int(int64_t(r.uid))), 2001)) / 1000.0 - 1.0);
	tmp[12] = float(out_entries);
	tmp[13] = float(int64_t(r.uid) & 0xFFFFF);
	tmp[14] = ki.lift;
	tmp[15] = yaw_unit;

	const int s0 = r.gpu_slots[0];
	gpu_set_slot_line(gk, s0, r.gpu_line0);
	const int abs0 = gk.base + s0;
	float *o = &gpu_items_.data[size_t(abs0) * beltn::FLOATS];
	if (std::memcmp(tmp, o, sizeof(tmp)) != 0) {
		std::memcpy(o, tmp, sizeof(tmp));
		gpu_items_.mark(abs0 / gpu_items_.per_page);
	}

	// Write pile copies with bit-exact memcmp guard
	for (int c = 1; c < copies; ++c) {
		const int sc = r.gpu_slots[c];
		const int absc = gk.base + sc;
		float tmpc[beltn::FLOATS] = {};
		tmpc[0] = float(s0 - sc);
		tmpc[1] = float(c);
		tmpc[2] = ki.pile;
		tmpc[12] = 16.0f;
		float *oc = &gpu_items_.data[size_t(absc) * beltn::FLOATS];
		if (std::memcmp(tmpc, oc, sizeof(tmpc)) != 0) {
			std::memcpy(oc, tmpc, sizeof(tmpc));
			gpu_items_.mark(absc / gpu_items_.per_page);
		}
	}

	// Track dead items and items flowing out onto off-screen lines
	if (r.hist.back().blk < 0) {
		if (!r.gpu_dead_queued) {
			r.gpu_dead_queued = 1;
			gpu_dead_recs_.push_back(idx);
		}
	} else {
		const int32_t last_bi = r.hist.back().blk;
		if (size_t(last_bi) < blocks_.size() && !gpu_blk_line_drawn(blocks_[size_t(last_bi)]) && !r.gpu_leaving_queued) {
			r.gpu_leaving_queued = 1;
			gpu_leaving_recs_.push_back(idx);
		}
	}
}

void BeltLinesDrawNative::gpu_rebuild_geo_and_lines(bool need_geo, bool need_lines,
		Ref<Image> &out_geo, Ref<Image> &out_lines, bool &bounds_changed) {
	const Engine &E = *eng_;
	const size_t NL = E.lines.size();
	gpu_lines_count_ = int32_t(NL);
	if (need_geo) {
		size_t total_pieces = 0;
		size_t total_pt_texels = 0;
		for (const Line &L : E.lines) {
			total_pieces += L.pieces.size();
			for (int32_t pi : L.pieces) {
				if (pi >= 0 && size_t(pi) < geo_.size() && geo_[size_t(pi)].has) {
					total_pt_texels += size_t((geo_[size_t(pi)].n + 1) / 2);
				}
			}
		}
		gpu_pts_start_ = int32_t(total_pieces);
		const size_t total_texels = std::max<size_t>(1, total_pieces + total_pt_texels);
		const int geo_rows = std::max(1, int((total_texels + GPU_TEX_W - 1) / GPU_TEX_W));
		gpu_geo_buf_.assign(size_t(GPU_TEX_W) * size_t(geo_rows) * 4, 0.0f);
		int32_t prow = 0;
		int32_t pt_texel = gpu_pts_start_;
		for (const Line &L : E.lines) {
			for (int32_t pi : L.pieces) {
				const Piece &P = E.pieces[size_t(pi)];
				const Geo *g = (pi >= 0 && size_t(pi) < geo_.size() && geo_[size_t(pi)].has) ? &geo_[size_t(pi)] : nullptr;
				const int n = g ? g->n : 0;
				float *po = &gpu_geo_buf_[size_t(prow) * 4];
				po[0] = float(P.off);
				po[1] = float(P.length);
				po[2] = float(pt_texel);
				po[3] = float(n + (g && g->hidden ? 1024 : 0));
				if (g && n > 0) {
					for (int k = 0; k < n; k += 2) {
						float *to = &gpu_geo_buf_[size_t(pt_texel) * 4];
						to[0] = g->x[k];
						to[1] = g->z[k];
						if (k + 1 < n) {
							to[2] = g->x[k + 1];
							to[3] = g->z[k + 1];
						} else {
							to[2] = g->x[k];
							to[3] = g->z[k];
						}
						pt_texel++;
					}
				}
				prow++;
			}
		}
		out_geo = make_table_image(gpu_geo_buf_, geo_rows);
		gpu_geo_gen_sent_ = geo_gen_;
	}
	if (need_lines) {
		const size_t line_texels = std::max<size_t>(1, NL);
		const int line_rows = std::max(1, int((line_texels + GPU_TEX_W - 1) / GPU_TEX_W));
		gpu_lines_buf_.assign(size_t(GPU_TEX_W) * size_t(line_rows) * 4, 0.0f);
		gpu_line_bounds_.assign(NL, LineBounds());
		int32_t prow = 0;
		bool has_b = false;
		float bx0 = 0.0f, bx1 = 0.0f, bz0 = 0.0f, bz1 = 0.0f;
		auto acc_pt = [&](float x0, float x1, float z0, float z1) {
			if (!has_b) {
				bx0 = x0;
				bx1 = x1;
				bz0 = z0;
				bz1 = z1;
				has_b = true;
			} else {
				bx0 = std::min(bx0, x0);
				bx1 = std::max(bx1, x1);
				bz0 = std::min(bz0, z0);
				bz1 = std::max(bz1, z1);
			}
		};
		for (size_t li = 0; li < NL; ++li) {
			const Line &L = E.lines[li];
			const bool dr = li < drawn_.size() && drawn_[li] != 0;
			float *lo = &gpu_lines_buf_[li * 4];
			lo[0] = float(prow);
			lo[1] = float(L.pieces.size());
			lo[2] = float(L.length);
			lo[3] = dr ? float(BLEND_FAR) : 0.0f; // (easing here is a block's own motion, up to twice the line's speed)
			if (dr) {
				bool any_geo = false;
				LineBounds &lb = gpu_line_bounds_[li];
				for (int32_t pi : L.pieces) {
					if (pi >= 0 && size_t(pi) < geo_.size() && geo_[size_t(pi)].has) {
						const Geo &g = geo_[size_t(pi)];
						acc_pt(g.x0, g.x1, g.z0, g.z1);
						if (!lb.has) {
							lb.x0 = g.x0;
							lb.x1 = g.x1;
							lb.z0 = g.z0;
							lb.z1 = g.z1;
							lb.has = true;
						} else {
							lb.x0 = std::min(lb.x0, g.x0);
							lb.x1 = std::max(lb.x1, g.x1);
							lb.z0 = std::min(lb.z0, g.z0);
							lb.z1 = std::max(lb.z1, g.z1);
						}
						any_geo = true;
					}
				}
				if (!any_geo) {
					const float fx0 = float(-L.length) / 256.0f;
					const float fz = float(li);
					acc_pt(fx0, 0.0f, fz, fz);
					lb = { true, fx0, 0.0f, fz, fz };
				}
			}
			prow += int32_t(L.pieces.size());
		}
		for (auto &kv : gpu_kinds_) {
			kv.second.bounds_dirty = true;
		}
		out_lines = make_table_image(gpu_lines_buf_, line_rows);
		gpu_lines_drawn_ = drawn_;
		if (has_b) {
			const AABB tight(Vector3(bx0, height_ - 1.0f, bz0), Vector3(std::max(bx1 - bx0, 0.1f), 4.0f, std::max(bz1 - bz0, 0.1f)));
			const float vol_old = aabb_volume(gpu_bounds_);
			const float vol_new = aabb_volume(tight);
			if (!gpu_bounds_valid_ || !gpu_bounds_.encloses(tight) || vol_old > 16.0f * vol_new + 4096.0f) {
				gpu_bounds_ = tight.grow(16.0f);
				gpu_bounds_valid_ = true;
				bounds_changed = true;
			}
		} else if (!gpu_bounds_valid_) {
			gpu_bounds_ = AABB(Vector3(-16.0f, height_ - 1.0f, -16.0f), Vector3(32.0f, 4.0f, 32.0f));
			gpu_bounds_valid_ = true;
			bounds_changed = true;
		}
	}
}

// ------------------------------------------------------------------ exact float32 shader mirror

namespace {

template <typename ItemSlotFn, typename BlkSlotFn, typename LineTexFn, typename GeoTexFn>
BeltLinesDrawNative::GpuEvalOut gpu_eval_slot_common(
		int abs_slot, float clk_rel, bool check_drawn_mask, int lines_count, float height, bool jump_hold, float jump_lim,
		const ItemSlotFn &item_slot, const BlkSlotFn &blk_slot, const LineTexFn &line_tex, const GeoTexFn &geo_tex) {
	BeltLinesDrawNative::GpuEvalOut out;
	if (lines_count <= 0 || abs_slot < 0) {
		return out;
	}
	float p[beltn::FLOATS];
	if (!item_slot(abs_slot, p)) {
		return out;
	}
	float tag = p[12];
	if (tag < 0.5f) {
		return out;
	}
	int copy_k = 0;
	float pile_step = 0.0f;
	if (tag > 8.0f) {
		out.is_copy = true;
		const int delta = int(std::round(p[0]));
		copy_k = int(std::round(p[1]));
		pile_step = p[2];
		abs_slot += delta;
		if (abs_slot < 0 || !item_slot(abs_slot, p)) {
			return out;
		}
		tag = p[12];
		if (tag < 0.5f || tag > 8.0f) {
			return out;
		}
	}
	const int n_entries = int(tag + 0.5f);
	const float t0_f = std::floor(clk_rel);
	const float frac = clk_rel - t0_f;
	float e0_blk = -1.0f, e0_off = 0.0f;
	v2_entry_at_f32(p, n_entries, t0_f, e0_blk, e0_off);
	if (e0_blk < -0.5f) {
		return out;
	}
	const int b0 = int(e0_blk + 0.5f);
	float bp0_buf[beltn::FLOATS];
	if (b0 < 0 || !blk_slot(b0, bp0_buf)) {
		return out;
	}
	float line0_f = -1.0f, bp0 = 0.0f;
	v2_block_place_f32(bp0_buf, t0_f, line0_f, bp0);
	const int line0 = int(line0_f + 0.5f);
	float L0[4];
	if (line0 < 0 || line0 >= lines_count || !line_tex(line0, L0)) {
		return out;
	}
	if (check_drawn_mask && L0[3] < 0.5f) {
		return out;
	}
	const float p0 = bp0 + e0_off;
	auto line_pt = [&](int line, float d, float &rx, float &ry, float &rz, float &rw) {
		float L[4];
		if (!line_tex(line, L)) {
			rx = -d / 256.0f;
			ry = height;
			rz = float(line);
			rw = 1.0f;
			return;
		}
		const int count = int(L[1] + 0.5f);
		if (count <= 0) {
			rx = -d / 256.0f;
			ry = height;
			rz = float(line);
			rw = 1.0f;
			return;
		}
		const int first = int(L[0] + 0.5f);
		int lo = 0;
		int hi = count - 1;
		int best = 0;
		const float fd = std::floor(d);
		for (int it = 0; it < 16 && lo <= hi; ++it) {
			const int m = (lo + hi) / 2;
			float gtmp[4];
			if (geo_tex(first + m, gtmp) && gtmp[0] <= fd) {
				best = m;
				lo = m + 1;
			} else {
				hi = m - 1;
			}
		}
		float P[4];
		if (!geo_tex(first + best, P)) {
			rx = -d / 256.0f;
			ry = height;
			rz = float(line);
			rw = 1.0f;
			return;
		}
		const float np = P[3];
		const bool hidden = np >= 1023.5f;
		const int n = int(np + 0.5f) - (hidden ? 1024 : 0);
		if (n < 2) {
			rx = -d / 256.0f;
			ry = height;
			rz = float(line);
			rw = hidden ? 0.0f : 1.0f;
			return;
		}
		float f = (d - P[0]) / std::max(P[1], 1.0f);
		f = f < 0.0f ? 0.0f : (f > 1.0f ? 1.0f : f);
		const float s = f * float(n - 1);
		const int i = std::min(int(s), n - 2);
		const int pt_base = int(P[2] + 0.5f);
		float tx0[4] = {};
		geo_tex(pt_base + (i / 2), tx0);
		float ax, az, bx, bz;
		if ((i % 2) == 0) {
			ax = tx0[0];
			az = tx0[1];
			bx = tx0[2];
			bz = tx0[3];
		} else {
			float tx1[4] = {};
			geo_tex(pt_base + (i / 2) + 1, tx1);
			ax = tx0[2];
			az = tx0[3];
			bx = tx1[0];
			bz = tx1[1];
		}
		const float w = s - float(i);
		rx = ax + (bx - ax) * w;
		ry = height;
		rz = az + (bz - az) * w;
		rw = hidden ? 0.0f : 1.0f;
	};
	float wx = 0.0f, wy = 0.0f, wz = 0.0f, ww = 0.0f;
	float place = p0;
	if (frac > 0.0f) {
		float e1_blk = -1.0f, e1_off = 0.0f;
		v2_entry_at_f32(p, n_entries, t0_f + 1.0f, e1_blk, e1_off);
		if (e1_blk > -0.5f) {
			const int b1 = int(e1_blk + 0.5f);
			float bp1_buf[beltn::FLOATS];
			if (b1 >= 0 && blk_slot(b1, bp1_buf)) {
				float line1_f = -1.0f, bp1 = 0.0f;
				v2_block_place_f32(bp1_buf, t0_f + 1.0f, line1_f, bp1);
				const int line1 = int(line1_f + 0.5f);
				if (line1 >= 0 && line1 < lines_count) {
					const float p1 = bp1 + e1_off;
					// (--belt-blend-limit) the line's own limit; a longer step on it stands at the first tick's place
					const float limit = L0[3] < 2.0f ? 128.0f : L0[3]; // (0: a line out of view, evaluated without the mask)
					const float reach = p1 > p0 && limit < 128.0f ? std::min(limit, 40.0f) : limit; // (backward no belt moves: corrections only)
					const float step = std::fabs(p1 - p0);
					if (line1 == line0 && step <= reach) {
						place = p0 + (p1 - p0) * frac;
						line_pt(line0, place, wx, wy, wz, ww);
					} else if (line1 == line0 && step <= 128.0f) {
						line_pt(line0, p0, wx, wy, wz, ww);
					} else {
						float ax, ay, az, aw, bx, by, bz, bw;
						line_pt(line0, p0, ax, ay, az, aw);
						line_pt(line1, p1, bx, by, bz, bw);
						const float dx = bx - ax, dz = bz - az;
						float jlim = jump_lim;
						if (line1 == line0 && limit < 128.0f) {
							jlim = jlim > 0.0f ? std::min(jlim, limit / 256.0f) : limit / 256.0f;
						}
						if (jlim > 0.0f && dx * dx + dz * dz > jlim * jlim) {
							const bool second = jump_lim > 0.0f && !jump_hold && (frac >= 0.5f);
							wx = second ? bx : ax;
							wy = second ? by : ay;
							wz = second ? bz : az;
							ww = second ? bw : aw;
						} else {
							wx = ax + (bx - ax) * frac;
							wy = ay + (by - ay) * frac;
							wz = az + (bz - az) * frac;
							ww = std::max(aw, bw);
						}
						place = -1.0f;
					}
				} else {
					line_pt(line0, p0, wx, wy, wz, ww);
				}
			} else {
				line_pt(line0, p0, wx, wy, wz, ww);
			}
		} else {
			line_pt(line0, p0, wx, wy, wz, ww);
		}
	} else {
		line_pt(line0, p0, wx, wy, wz, ww);
	}
	out.valid = true;
	out.hidden = (ww < 0.5f);
	out.line = line0;
	out.place = place;
	out.x = wx;
	out.base_y = wy;
	out.y = wy + p[14] + pile_step * float(copy_k);
	out.z = wz;
	const int uid20 = int(std::round(p[13]));
	const uint32_t lh = beltn::lattice_hash(int64_t(uid20), 17);
	out.jitter = float((lh >> 16) & 65535u) / 32767.5f - 1.0f;
	out.turn = p[15] * float(beltn::item_max_yaw) + BeltLinesDrawNative::PILE_TURN * float(copy_k);
	out.copy_k = copy_k;
	return out;
}

} // namespace

BeltLinesDrawNative::GpuEvalOut BeltLinesDrawNative::gpu_eval_slot(int abs_slot, float clk_rel, bool check_drawn_mask) const {
	auto item_slot = [&](int s, float *out16) -> bool {
		const size_t o = size_t(s) * beltn::FLOATS;
		if (o + 15 >= gpu_items_.data.size()) {
			return false;
		}
		std::memcpy(out16, &gpu_items_.data[o], sizeof(float) * beltn::FLOATS);
		return true;
	};
	auto blk_slot = [&](int b, float *out16) -> bool {
		const size_t o = size_t(b) * beltn::FLOATS;
		if (o + 15 >= gpu_blocks_.data.size()) {
			return false;
		}
		std::memcpy(out16, &gpu_blocks_.data[o], sizeof(float) * beltn::FLOATS);
		return true;
	};
	auto line_tex = [&](int l, float *out4) -> bool {
		const size_t o = size_t(l) * 4;
		if (o + 3 >= gpu_lines_buf_.size()) {
			return false;
		}
		std::memcpy(out4, &gpu_lines_buf_[o], sizeof(float) * 4);
		return true;
	};
	auto geo_tex = [&](int idx, float *out4) -> bool {
		const size_t o = size_t(idx) * 4;
		if (o + 3 >= gpu_geo_buf_.size()) {
			return false;
		}
		std::memcpy(out4, &gpu_geo_buf_[o], sizeof(float) * 4);
		return true;
	};
	return gpu_eval_slot_common(abs_slot, clk_rel, check_drawn_mask, gpu_lines_count_, gpu_height_,
			draw_jump_hold_.load(std::memory_order_relaxed), draw_jump_.load(std::memory_order_relaxed),
			item_slot, blk_slot, line_tex, geo_tex);
}

BeltLinesDrawNative::GpuEvalOut BeltLinesDrawNative::gpu_eval_slot_from_shadow(const GpuUploadShadow &sh, int abs_slot, float clk_rel,
		bool check_drawn_mask) {
	const int ip_per = (sh.items_w * sh.items_h) / beltn::TEXELS;
	const int bp_per = (sh.blocks_w * sh.blocks_h) / beltn::TEXELS;
	auto item_slot = [&](int s, float *out16) -> bool {
		if (ip_per <= 0 || s < 0) {
			return false;
		}
		const int layer = s / ip_per;
		if (layer < 0 || size_t(layer) >= sh.items_pages.size()) {
			return false;
		}
		const size_t o = size_t(s - layer * ip_per) * beltn::FLOATS;
		const std::vector<float> &pg = sh.items_pages[size_t(layer)];
		if (o + 15 >= pg.size()) {
			return false;
		}
		std::memcpy(out16, &pg[o], sizeof(float) * beltn::FLOATS);
		return true;
	};
	auto blk_slot = [&](int b, float *out16) -> bool {
		if (bp_per <= 0 || b < 0) {
			return false;
		}
		const int layer = b / bp_per;
		if (layer < 0 || size_t(layer) >= sh.blocks_pages.size()) {
			return false;
		}
		const size_t o = size_t(b - layer * bp_per) * beltn::FLOATS;
		const std::vector<float> &pg = sh.blocks_pages[size_t(layer)];
		if (o + 15 >= pg.size()) {
			return false;
		}
		std::memcpy(out16, &pg[o], sizeof(float) * beltn::FLOATS);
		return true;
	};
	auto line_tex = [&](int l, float *out4) -> bool {
		const size_t o = size_t(l) * 4;
		if (o + 3 >= sh.lines.size()) {
			return false;
		}
		std::memcpy(out4, &sh.lines[o], sizeof(float) * 4);
		return true;
	};
	auto geo_tex = [&](int idx, float *out4) -> bool {
		const size_t o = size_t(idx) * 4;
		if (o + 3 >= sh.geo.size()) {
			return false;
		}
		std::memcpy(out4, &sh.geo[o], sizeof(float) * 4);
		return true;
	};
	const int lc = int(sh.params.w + 0.5f);
	return gpu_eval_slot_common(abs_slot, clk_rel, check_drawn_mask, lc, sh.params.y,
			draw_jump_hold_.load(std::memory_order_relaxed), draw_jump_.load(std::memory_order_relaxed),
			item_slot, blk_slot, line_tex, geo_tex);
}

// ------------------------------------------------------------------ gpu_frame & staged GPU uploads

bool BeltLinesDrawNative::gpu_frame_core_cfg(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band,
		const Vector3 &req_square, const FrameCfg *job_cfg, GpuStagedFrame &out) {
	if (snap_gpu_on()) {
		return gpu_frame_snap_core(lines, drawn, mv_on, mv_max_band, req_square, job_cfg, out);
	}
	return gpu_frame_core(lines, drawn, mv_on, mv_max_band, out);
}

bool BeltLinesDrawNative::gpu_frame_core(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band, GpuStagedFrame &out) {
	if (snap_gpu_on()) {
		return gpu_frame_snap_core(lines, drawn, mv_on, mv_max_band, Vector3(0.0f, 0.0f, -1.0f), nullptr, out);
	}
	out = GpuStagedFrame();
	tables_wait();
	const int64_t t_lock = beltn::now_us();
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock() && frame_skip_) {
		st_frame_skips_++;
		st_skip_run_++;
		st_skip_run_max_ = std::max(st_skip_run_max_, st_skip_run_);
		out.valid = true;
		out.skipped = true;
		return true;
	}
	st_skip_run_ = 0;
	if (!lk.owns_lock()) {
		const bool rs = cap_resync_.load();
		frame_wants_.store(true);
		lk.lock();
		frame_wants_.store(false);
		const int64_t w = beltn::now_us() - t_lock;
		st_lock_waits_++;
		st_lock_wait_us_ += w;
		st_lock_wait_max_ = std::max(st_lock_wait_max_, w);
		st_resync_waits_ += rs ? 1 : 0;
	}
	if (!eng_) {
		return false;
	}
	std::lock_guard<std::mutex> gpu_lk(gpu_frame_mx_);
	drain_requeue_locked();
	const int64_t t_start = beltn::now_us();
	apply_pending_locked();
	refresh_geo();
	gpu_height_ = height_;
	const size_t n_lines = eng_->lines.size();
	// Compute drawn_ mask (lines filter + optional view_on_ filter), same as frame()
	drawn_.assign(n_lines, lines.is_empty() ? 1 : 0);
	for (int64_t i = 0; i < lines.size(); ++i) {
		if (lines[i] >= 0 && size_t(lines[i]) < n_lines) {
			drawn_[size_t(lines[i])] = 1;
		}
	}
	if (view_on_) {
		for (size_t li = 0; li < n_lines; ++li) {
			if (!drawn_[li]) {
				continue;
			}
			bool in = false;
			for (int32_t pi : eng_->lines[li].pieces) {
				if (pi < 0 || size_t(pi) >= geo_.size() || !geo_[size_t(pi)].has) {
					in = true;
					break;
				}
				const Geo &g = geo_[size_t(pi)];
				if (g.x1 >= view_[0] && g.x0 <= view_[2] && g.z1 >= view_[1] && g.z0 <= view_[3]) {
					in = true;
					break;
				}
			}
			if (!in) {
				drawn_[li] = 0;
				st_culled_++;
			}
		}
	}
	const int64_t t0 = int64_t(std::floor(drawn));
	const bool had_drawn = gpu_has_drawn_;
	const double prev_drawn = gpu_last_drawn_;
	const bool drawn_changed = (drawn_ != gpu_lines_drawn_);
	frame_t0_.store(t0);
	pruned_t0_ = t0;
	gpu_last_t0_ = t0;
	gpu_last_drawn_ = drawn;
	gpu_has_drawn_ = true;

	// Initialize or auto-rebase epoch
	bool rebased = false;
	if (gpu_base_ == INT64_MIN || t0 - gpu_base_ > REBASE_SPAN || gpu_base_ - t0 > REBASE_SPAN) {
		gpu_rebase(t0);
		rebased = true;
	}

	// View-line scoping delta scan ONLY when drawn_ mask actually changed (0 cost while standing still)
	if (!rebased && drawn_changed) {
		for (size_t bi = 0; bi < blocks_.size(); ++bi) {
			const DBlock &b = blocks_[bi];
			if (!b.live || b.line < 0) {
				continue;
			}
			const bool was = size_t(b.line) < gpu_lines_drawn_.size() && gpu_lines_drawn_[size_t(b.line)] != 0;
			const bool now = size_t(b.line) < drawn_.size() && drawn_[size_t(b.line)] != 0;
			if (was != now) {
				mark_gpu_blk_dirty(int32_t(bi));
			}
		}
		for (size_t ri = 0; ri < recs_.size(); ++ri) {
			const ItemRec &r = recs_[ri];
			if (!r.live) {
				continue;
			}
			const bool has_slot = (r.gpu_key != INT64_MIN);
			const bool wants = gpu_rec_wants_slot(r, t0);
			if (has_slot != wants) {
				mark_gpu_rec_dirty(int32_t(ri));
			}
		}
	}

	// Consolidate merged draw blocks once per drawn tick (same as CPU frame())
	if (!mid_capture_ && t0 != lean_cons_t0_) {
		lean_cons_t0_ = t0;
		const int64_t tc = beltn::now_us();
		consolidate(t0);
		st_ph_cons_ += beltn::now_us() - tc;
		st_ph_cons_n_++;
	}

	// Once per drawn tick: prune expired dead items/blocks, off-screen leavers, >4-kf blocks, and smooth wakeups
	if (t0 != gpu_pruned_t0_) {
		gpu_pruned_t0_ = t0;
		// Dead items (0 GPU writes for off-screen items!)
		size_t wd = 0;
		for (size_t i = 0; i < gpu_dead_recs_.size(); ++i) {
			const int32_t ri = gpu_dead_recs_[i];
			if (ri < 0 || size_t(ri) >= recs_.size()) {
				continue;
			}
			ItemRec &r = recs_[size_t(ri)];
			if (!r.live || r.hist.empty() || r.hist.back().blk >= 0) {
				r.gpu_dead_queued = 0;
				continue;
			}
			size_t drop = 0;
			while (drop + 1 < r.hist.size() && r.hist[drop + 1].from <= t0 - 1) {
				drop++;
			}
			if (drop > 0) {
				r.hist.erase_front(drop);
			}
			if (r.hist.size() == 1 && r.hist[0].blk < 0 && r.hist[0].from < t0 - 1) {
				if (r.gpu_key != INT64_MIN || r.gpu_synth_slot >= 0) {
					gpu_free_rec_slots(ri);
				}
				r.live = false;
				live_recs_count_--;
				r.gpu_dead_queued = 0;
				r.gpu_leaving_queued = 0;
				by_uid_.erase(r.uid);
				rec_free_.push_back(ri);
			} else {
				gpu_dead_recs_[wd++] = ri;
			}
		}
		gpu_dead_recs_.resize(wd);

		// Items that flowed from a drawn line onto an off-screen line: free GPU slots once fully off-screen
		size_t wlv = 0;
		for (size_t i = 0; i < gpu_leaving_recs_.size(); ++i) {
			const int32_t ri = gpu_leaving_recs_[i];
			if (ri < 0 || size_t(ri) >= recs_.size()) {
				continue;
			}
			ItemRec &r = recs_[size_t(ri)];
			if (!r.live || r.gpu_key == INT64_MIN) {
				r.gpu_leaving_queued = 0;
				continue;
			}
			if (!gpu_rec_wants_slot(r, t0)) {
				gpu_free_rec_slots(ri);
				r.gpu_leaving_queued = 0;
			} else if (r.hist.back().blk >= 0 && !gpu_blk_line_drawn(blocks_[size_t(r.hist.back().blk)])) {
				gpu_leaving_recs_[wlv++] = ri;
			} else {
				r.gpu_leaving_queued = 0;
			}
		}
		gpu_leaving_recs_.resize(wlv);

		// Dead blocks (0 GPU writes if b.gpu_slot < 0!)
		size_t wb = 0;
		for (size_t i = 0; i < gpu_dead_blks_.size(); ++i) {
			const int32_t bi = gpu_dead_blks_[i];
			if (bi < 0 || size_t(bi) >= blocks_.size()) {
				continue;
			}
			DBlock &b = blocks_[size_t(bi)];
			if (!b.live || b.dead < 0) {
				b.gpu_dead_queued = 0;
				continue;
			}
			if (b.dead < t0 - 2) {
				if (b.gpu_slot >= 0) {
					gpu_free_blk_slot(bi);
				}
				b.live = false;
				live_blocks_count_--;
				b.kf.clear();
				b.gpu_ref_cnt = 0;
				b.gpu_gen++;
				b.gpu_dead_queued = 0;
				b.gpu_long = 0;
				b.gpu_smooth_queued = 0;
				b.gpu_smooth_until = INT64_MIN;
				b.gpu_hold_start = -1.0e30;
				retired_pending_ = true;
				blk_free_.push_back(bi);
			} else {
				gpu_dead_blks_[wb++] = bi;
			}
		}
		gpu_dead_blks_.resize(wb);

		// Long (>4-kf) blocks: keep b.kf pruned for all blocks, only mark GPU dirty if allocated!
		size_t wl = 0;
		for (size_t i = 0; i < gpu_long_blks_.size(); ++i) {
			const int32_t bi = gpu_long_blks_[i];
			if (bi < 0 || size_t(bi) >= blocks_.size()) {
				continue;
			}
			DBlock &b = blocks_[size_t(bi)];
			if (!b.live || b.kf.size() <= GPU_KF) {
				b.gpu_long = 0;
				continue;
			}
			size_t drop = 0;
			while (drop + 1 < b.kf.size() && b.kf[drop + 1].t <= t0 - 1) {
				drop++;
			}
			if (drop > 0) {
				b.kf.erase(b.kf.begin(), b.kf.begin() + drop);
			}
			if (b.gpu_slot >= 0 && !b.kf.empty()) {
				size_t act = 0;
				for (size_t k = 1; k < b.kf.size(); ++k) {
					if (b.kf[k].t <= t0) {
						act = k;
					} else {
						break;
					}
				}
				const size_t start = b.kf.size() > GPU_KF ? std::min(act, b.kf.size() - GPU_KF) : 0;
				if (b.kf[start].t != b.gpu_packed_t) {
					mark_gpu_blk_dirty(bi);
				}
			}
			if (b.kf.size() > GPU_KF) {
				gpu_long_blks_[wl++] = bi;
			} else {
				b.gpu_long = 0;
			}
		}
		gpu_long_blks_.resize(wl);

		// Smooth block wakeups (only blocks with unpacked future KFs or spike at cap_tick_)
		size_t ws = 0;
		for (size_t i = 0; i < gpu_smooth_blks_.size(); ++i) {
			const int32_t bi = gpu_smooth_blks_[i];
			if (bi < 0 || size_t(bi) >= blocks_.size()) {
				continue;
			}
			DBlock &b = blocks_[size_t(bi)];
			if (!b.live || b.gpu_slot < 0 || b.gpu_smooth_until == INT64_MIN) {
				b.gpu_smooth_queued = 0;
				b.gpu_smooth_until = INT64_MIN;
				continue;
			}
			if (t0 >= b.gpu_smooth_until) {
				b.gpu_smooth_queued = 0;
				b.gpu_smooth_until = INT64_MIN;
				mark_gpu_blk_dirty(bi);
			} else {
				gpu_smooth_blks_[ws++] = bi;
			}
		}
		gpu_smooth_blks_.resize(ws);

		// Synthetic block expiry (re-marks item dirty so it returns to its real block once caught up)
		size_t wsy = 0;
		for (size_t i = 0; i < gpu_synth_blks_.size(); ++i) {
			const GpuSynthBlk &sb = gpu_synth_blks_[i];
			if (sb.rec < 0 || size_t(sb.rec) >= recs_.size() || !recs_[size_t(sb.rec)].live ||
					recs_[size_t(sb.rec)].gpu_synth_slot != sb.slot) {
				continue;
			}
			if (t0 >= sb.expire_t0) {
				mark_gpu_rec_dirty(sb.rec);
			} else {
				gpu_synth_blks_[wsy++] = sb;
			}
		}
		gpu_synth_blks_.resize(wsy);

		// Future same-line hist transition wakeups
		size_t wfr = 0;
		for (size_t i = 0; i < gpu_future_recs_.size(); ++i) {
			const GpuFutureRec &fr = gpu_future_recs_[i];
			if (fr.rec < 0 || size_t(fr.rec) >= recs_.size() || !recs_[size_t(fr.rec)].live ||
					recs_[size_t(fr.rec)].gpu_key == INT64_MIN) {
				continue;
			}
			if (t0 >= fr.wake_t0) {
				mark_gpu_rec_dirty(fr.rec);
			} else {
				gpu_future_recs_[wfr++] = fr;
			}
		}
		gpu_future_recs_.resize(wfr);
	}

	// Sliced LOD re-banding
	gpu_snapshot_ready_keys();
	const int rebanded = gpu_sweep_bands(t0);

	// Step A: Pre-flush snapshot of previously drawn positions for analytical back_hold & ease
	const float clk_rel = float(drawn - double(gpu_base_));
	const float t0_f = std::floor(clk_rel);
	const float prev_clk_rel = float(prev_drawn - double(gpu_base_));
	const bool want_smooth = (back_hold_ || ease_on_) && !rebased && had_drawn && drawn >= prev_drawn && (drawn - prev_drawn) < 30.0;

	gpu_s_blks_.clear();
	gpu_s_blks_.swap(gpu_dirty_blks_);
	gpu_s_rcs_.clear();
	gpu_s_rcs_.swap(gpu_dirty_recs_);
	const std::vector<int32_t> &blks = gpu_s_blks_;
	const std::vector<int32_t> &rcs = gpu_s_rcs_;

	gpu_s_stamp_++;
	if (gpu_s_stamp_ == 0) {
		gpu_s_stamp_ = 1;
		std::fill(gpu_s_blk_snap_stamp_.begin(), gpu_s_blk_snap_stamp_.end(), 0u);
		std::fill(gpu_s_rec_snap_stamp_.begin(), gpu_s_rec_snap_stamp_.end(), 0u);
		std::fill(gpu_s_new_blk_stamp_.begin(), gpu_s_new_blk_stamp_.end(), 0u);
		std::fill(gpu_s_vote_stamp_.begin(), gpu_s_vote_stamp_.end(), 0u);
	}
	const uint32_t stamp = gpu_s_stamp_;

	if (want_smooth) {
		if (!blks.empty()) {
			if (gpu_s_blk_snap_stamp_.size() < blocks_.size()) {
				gpu_s_blk_snap_stamp_.resize(blocks_.size(), 0u);
				gpu_s_blk_snap_val_.resize(blocks_.size());
			}
			for (int32_t bi : blks) {
				if (bi < 0 || size_t(bi) >= blocks_.size()) {
					continue;
				}
				const DBlock &b = blocks_[size_t(bi)];
				if (b.gpu_slot >= 0 && size_t(b.gpu_slot) * beltn::FLOATS + 15 < gpu_blocks_.data.size()) {
					float ol_f = -1.0f, op = 0.0f;
					v2_block_drawn_place_f32(&gpu_blocks_.data[size_t(b.gpu_slot) * beltn::FLOATS], prev_clk_rel, ol_f, op);
					const int32_t ol = int32_t(ol_f + 0.5f);
					if (ol >= 0) {
						gpu_s_blk_snap_stamp_[size_t(bi)] = stamp;
						gpu_s_blk_snap_val_[size_t(bi)] = { ol, op };
					}
				}
			}
		}
		if (!rcs.empty()) {
			if (gpu_s_rec_snap_stamp_.size() < recs_.size()) {
				gpu_s_rec_snap_stamp_.resize(recs_.size(), 0u);
				gpu_s_rec_snap_val_.resize(recs_.size());
			}
			for (int32_t ri : rcs) {
				if (ri < 0 || size_t(ri) >= recs_.size()) {
					continue;
				}
				const ItemRec &r = recs_[size_t(ri)];
				if (r.gpu_key != INT64_MIN && r.gpu_slots[0] >= 0) {
					auto kit = gpu_kinds_.find(r.gpu_key);
					if (kit != gpu_kinds_.end()) {
						const GpuEvalOut ev = gpu_eval_slot(kit->second.base + r.gpu_slots[0], prev_clk_rel, false);
						if (ev.valid && ev.line >= 0 && ev.place >= 0.0f) {
							gpu_s_rec_snap_stamp_[size_t(ri)] = stamp;
							gpu_s_rec_snap_val_[size_t(ri)] = { ev.line, ev.place };
						}
					}
				}
			}
		}
	}

	// Step B: Drain deferred block slot frees (from capture truncations & freed synthetic slots)
	if (!gpu_deferred_free_blk_slots_.empty()) {
		for (int32_t slot : gpu_deferred_free_blk_slots_) {
			gpu_release_blk_slot_raw(slot);
		}
		gpu_deferred_free_blk_slots_.clear();
	}

	// Track genuinely brand-new blocks (had gpu_slot < 0 before Step C) so Step D never perturbs existing blocks
	bool any_new_blks = false;
	if (want_smooth && !blks.empty()) {
		if (gpu_s_new_blk_stamp_.size() < blocks_.size()) {
			gpu_s_new_blk_stamp_.resize(blocks_.size(), 0u);
		}
		for (int32_t bi : blks) {
			if (bi >= 0 && size_t(bi) < blocks_.size() && blocks_[size_t(bi)].live && blocks_[size_t(bi)].gpu_slot < 0) {
				gpu_s_new_blk_stamp_[size_t(bi)] = stamp;
				any_new_blks = true;
			}
		}
	}

	// Step C: Flush dirty blocks
	for (int32_t bi : blks) {
		if (bi >= 0 && size_t(bi) < blocks_.size()) {
			const GpuSnapPos *sp = (size_t(bi) < gpu_s_blk_snap_stamp_.size() && gpu_s_blk_snap_stamp_[size_t(bi)] == stamp)
					? &gpu_s_blk_snap_val_[size_t(bi)] : nullptr;
			gpu_sync_blk(bi, t0, sp, prev_clk_rel, clk_rel, t0_f);
		}
	}

	// Step D: Group brand-new blocks B_new receiving shifted dirty items -> smooth whole block FIRST (0 synthetic slots!)
	// Handles BOTH active-now (e0.from <= t0) AND next-tick (e1.from == t0 + 1, b.born == t0 + 1) whole-block switches!
	if (want_smooth && !rcs.empty() && any_new_blks) {
		if (gpu_s_vote_stamp_.size() < blocks_.size()) {
			gpu_s_vote_stamp_.resize(blocks_.size(), 0u);
			gpu_s_vote_idx_.resize(blocks_.size(), -1);
		}
		size_t votes_n = 0;
		auto get_vote = [&](int32_t bi) -> GpuNewBlkVote & {
			if (gpu_s_vote_stamp_[size_t(bi)] != stamp) {
				gpu_s_vote_stamp_[size_t(bi)] = stamp;
				const int32_t vi = int32_t(votes_n++);
				gpu_s_vote_idx_[size_t(bi)] = vi;
				if (size_t(vi) >= gpu_s_votes_.size()) {
					gpu_s_votes_.emplace_back();
				}
				GpuNewBlkVote &v = gpu_s_votes_[size_t(vi)];
				v.bi = bi;
				v.next_tick = false;
				v.total = 0;
				v.shifted = 0;
				v.bins.clear();
				return v;
			}
			return gpu_s_votes_[size_t(gpu_s_vote_idx_[size_t(bi)])];
		};
		auto add_vote_bin = [](GpuNewBlkVote &v, int32_t q, double shift) {
			for (GpuVoteBin &bk : v.bins) {
				if (bk.q == q) {
					bk.count++;
					bk.sum += shift;
					return;
				}
			}
			v.bins.push_back({ q, 1, shift });
		};
		const float frac = clk_rel - t0_f;
		const double dt = std::max(0.0, double(clk_rel) - double(prev_clk_rel));
		const double eff_bc = eff_back_cap_val(smooth_mode_, back_cap_);
		const double eff_ht = eff_hold_ticks_val(smooth_mode_, back_hold_ticks_);
		const double eff_es = eff_ease_snap_val(smooth_mode_, ease_snap_);
		const double fwd_cap = std::min(eff_es, EASE_JUMP_CAP);
		const bool smooth_on_v = (smooth_mode_ != SMOOTH_OFF) && back_hold_;
		const bool ease_on_v = (smooth_mode_ != SMOOTH_OFF) && ease_on_;
		for (int32_t ri : rcs) {
			const ItemRec &r = recs_[size_t(ri)];
			if (!gpu_rec_wants_slot(r, t0)) {
				continue;
			}
			const size_t nh = r.hist.size();
			size_t fe = 0;
			while (fe + 1 < nh && r.hist[fe + 1].from <= t0) {
				fe++;
			}
			if (fe >= nh || r.hist[fe].from > t0 || r.hist[fe].blk < 0) {
				continue;
			}
			const Entry &e0 = r.hist[fe];
			const int32_t bi0 = e0.blk;
			// Case D1: active block at t0 is a brand-new B_new
			const bool has_rec_snap = size_t(ri) < gpu_s_rec_snap_stamp_.size() && gpu_s_rec_snap_stamp_[size_t(ri)] == stamp;
			const bool bi0_is_new = size_t(bi0) < gpu_s_new_blk_stamp_.size() && gpu_s_new_blk_stamp_[size_t(bi0)] == stamp;
			if (has_rec_snap && bi0_is_new && size_t(bi0) < blocks_.size()) {
				const GpuSnapPos &rsnap = gpu_s_rec_snap_val_[size_t(ri)];
				const DBlock &b = blocks_[size_t(bi0)];
				if (b.live && b.gpu_slot >= 0 && b.line == rsnap.line) {
					GpuNewBlkVote &v = get_vote(bi0);
					v.total++;
					const double p_t0 = double(place_at(b, t0)) + double(e0.off);
					const double v_b = std::min(0.0, double(place_at(b, t0 + 1) - place_at(b, t0)));
					const double p_now = p_t0 + v_b * double(frac);
					const double shift = p_now - double(rsnap.place);
					const double speed = (b.line >= 0 && eng_ && size_t(b.line) < eng_->lines.size()) ? double(eng_->lines[size_t(b.line)].speed) : 0.0;
					const bool trig_b = smooth_on_v && shift > 0.05 && shift <= eff_bc;
					const bool trig_f = ease_on_v && speed > 0.0 && (-shift) > std::max(2.0 * speed * dt, 0.05) && (-shift) <= fwd_cap;
					if (trig_b || trig_f) {
						v.shifted++;
						const int32_t q = int32_t(std::lround(shift * 4.0));
						add_vote_bin(v, q, shift);
					}
					continue;
				}
			}
			// Case D2: next-tick transition e0 -> e1 at t0 + 1 onto a brand-new B_new born at t0 + 1
			if (fe + 1 < nh && r.hist[fe + 1].from == t0 + 1 && r.hist[fe + 1].blk >= 0) {
				const Entry &e1 = r.hist[fe + 1];
				const int32_t bi1 = e1.blk;
				const bool bi1_is_new = size_t(bi1) < gpu_s_new_blk_stamp_.size() && gpu_s_new_blk_stamp_[size_t(bi1)] == stamp;
				if (bi1_is_new && size_t(bi0) < blocks_.size() && size_t(bi1) < blocks_.size()) {
					const DBlock &b0 = blocks_[size_t(bi0)];
					const DBlock &b1 = blocks_[size_t(bi1)];
					if (b0.live && b1.live && b1.gpu_slot >= 0 && b1.born == t0 + 1 && b0.line == b1.line) {
						double p0 = double(place_at(b0, t0)) + double(e0.off);
						if (b0.gpu_slot >= 0) {
							float l0_f = -1.0f, bp0 = 0.0f;
							v2_block_place_f32(&gpu_blocks_.data[size_t(b0.gpu_slot) * beltn::FLOATS], t0_f, l0_f, bp0);
							p0 = double(bp0) + double(e0.off);
						}
						const double p1 = double(place_at(b1, t0 + 1)) + double(e1.off);
						const double shift = p1 - p0;
						const double speed = (b1.line >= 0 && eng_ && size_t(b1.line) < eng_->lines.size()) ? double(eng_->lines[size_t(b1.line)].speed) : 0.0;
						GpuNewBlkVote &v = get_vote(bi1);
						v.next_tick = true;
						v.total++;
						const bool trig_b = smooth_on_v && shift > 0.05 && shift <= eff_bc;
						const bool trig_f = ease_on_v && speed > 0.0 && (-shift) > 2.0 * speed + 0.05 && (-shift) <= fwd_cap;
						if (trig_b || trig_f) {
							v.shifted++;
							const int32_t q = int32_t(std::lround(shift * 4.0));
							add_vote_bin(v, q, shift);
						}
					}
				}
			}
		}
		for (size_t vi = 0; vi < votes_n; ++vi) {
			const GpuNewBlkVote &v = gpu_s_votes_[vi];
			const int32_t bi = v.bi;
			if (v.shifted == 0 || v.shifted != v.total) {
				continue;
			}
			int best_cnt = 0;
			double best_shift = 0.0;
			for (const GpuVoteBin &bk : v.bins) {
				if (bk.count > best_cnt) {
					best_cnt = bk.count;
					best_shift = bk.sum / double(bk.count);
				}
			}
			if (best_cnt * 2 < v.total) {
				continue;
			}
			DBlock &b = blocks_[size_t(bi)];
			const double speed = (b.line >= 0 && eng_ && size_t(b.line) < eng_->lines.size()) ? double(eng_->lines[size_t(b.line)].speed) : 0.0;
			float tmp[beltn::FLOATS] = {};
			double t_end = 0.0;
			bool ok = false;
			if (!v.next_tick) {
				const double p_blk_t0 = double(place_at(b, t0));
				const double v_blk = std::min(0.0, double(place_at(b, t0 + 1) - place_at(b, t0)));
				const double p_blk_now = p_blk_t0 + v_blk * double(frac);
				const float old_blk_place = float(p_blk_now - best_shift);
				ok = gpu_pack_smooth_kf(tmp, b.line, old_blk_place, prev_clk_rel, clk_rel, t0_f,
						p_blk_t0, v_blk, speed, b.gpu_hold_start, t_end);
			} else {
				// B_new born at t0 + 1: anchor smooth KFs at t0_f with old_blk_place = place(t0+1) - best_shift
				const double p_blk_t1 = double(place_at(b, t0 + 1));
				const double v_blk = std::min(0.0, double(place_at(b, t0 + 2) - place_at(b, t0 + 1)));
				const double p_at_t0_proj = p_blk_t1 - v_blk * 1.0;
				const float old_blk_place = float(p_blk_t1 - best_shift);
				ok = gpu_pack_smooth_kf(tmp, b.line, old_blk_place, t0_f, t0_f + 1.0f, t0_f,
						p_at_t0_proj, v_blk, speed, b.gpu_hold_start, t_end);
			}
			if (ok) {
				int out_n = int(tmp[1] + 0.5f);
				const int64_t end_tick = gpu_base_ + int64_t(std::ceil(t_end));
				const int64_t ref_t = v.next_tick ? (t0 + 1) : t0;
				const double ref_p = double(place_at(b, ref_t));
				const double raw_ref_v = double(place_at(b, ref_t + 1) - place_at(b, ref_t));
				const double ref_v = std::min(0.0, raw_ref_v);
				bool scheduled_pos_v = false;
				if (raw_ref_v > 0.01) {
					int64_t t_seg_end = ref_t + 1;
					for (size_t k = 0; k < b.kf.size(); ++k) {
						if (b.kf[k].t > ref_t) {
							t_seg_end = b.kf[k].t;
							break;
						}
					}
					int64_t wt = std::min(end_tick, t_seg_end);
					if (smooth_on_v) {
						const double init_gap = std::max(0.0, best_shift);
						const int64_t t_cap = ref_t + int64_t(std::floor(std::max(0.0, eff_bc - init_gap) / std::max(raw_ref_v, 0.01))) + 1;
						wt = std::min(wt, t_cap);
						if (b.gpu_hold_start > -1.0e20) {
							const int64_t t_hold_end = gpu_base_ + int64_t(std::ceil(b.gpu_hold_start + eff_ht));
							if (t_hold_end > t0) {
								wt = std::min(wt, t_hold_end);
							}
							if (back_slack_ > 0.0) {
								const int64_t t_slack = (init_gap >= back_slack_)
										? std::max(t0 + 1, ref_t)
										: (ref_t + int64_t(std::floor((back_slack_ - init_gap) / std::max(raw_ref_v, 0.01))) + 1);
								wt = std::min(wt, t_slack);
							}
						}
					}
					wt = std::max(t0 + 1, wt);
					if (b.gpu_smooth_until == INT64_MIN || wt < b.gpu_smooth_until) {
						b.gpu_smooth_until = wt;
					}
					if (!b.gpu_smooth_queued) {
						b.gpu_smooth_queued = 1;
						gpu_smooth_blks_.push_back(bi);
					}
					scheduled_pos_v = true;
				}
				if (!scheduled_pos_v) {
					for (size_t k = 0; k < b.kf.size(); ++k) {
						const KF &fk = b.kf[k];
						if (fk.t <= ref_t) {
							continue;
						}
						if (std::fabs(double(fk.p) - (ref_p + ref_v * double(fk.t - ref_t))) < 0.01 && std::fabs(double(fk.v) - ref_v) < 0.01) {
							continue;
						}
						if (fk.t > end_tick && out_n < GPU_KF && fk.v <= 0) {
							tmp[4 + out_n * 3 + 0] = float(fk.t - gpu_base_);
							tmp[4 + out_n * 3 + 1] = float(fk.p);
							tmp[4 + out_n * 3 + 2] = float(fk.v);
							out_n++;
						} else {
							const int64_t wt = std::max(t0 + 1, std::min(end_tick, fk.t - 1));
							if (b.gpu_smooth_until == INT64_MIN || wt < b.gpu_smooth_until) {
								b.gpu_smooth_until = wt;
							}
							if (!b.gpu_smooth_queued) {
								b.gpu_smooth_queued = 1;
								gpu_smooth_blks_.push_back(bi);
							}
							break;
						}
					}
				}
				tmp[1] = float(out_n);
				gpu_write_blk_slot(b.gpu_slot, tmp);
			}
		}
	}

	// Step E: Flush dirty items (with outlier synthetic block fallback & future same-line wakeups)
	for (int32_t ri : rcs) {
		if (ri >= 0 && size_t(ri) < recs_.size()) {
			const GpuSnapPos *sp = (size_t(ri) < gpu_s_rec_snap_stamp_.size() && gpu_s_rec_snap_stamp_[size_t(ri)] == stamp)
					? &gpu_s_rec_snap_val_[size_t(ri)] : nullptr;
			gpu_sync_rec(ri, t0, sp, prev_clk_rel, clk_rel, t0_f);
		}
	}

	// Rebuild lines & geo textures only when changed
	const bool need_geo = (gpu_geo_gen_sent_ != geo_gen_) || gpu_geo_buf_.empty();
	const bool need_lines = need_geo || (gpu_lines_drawn_ != drawn_) || gpu_lines_buf_.empty();
	Ref<Image> geo_img, lines_img;
	bool bounds_changed = false;
	if (need_geo || need_lines) {
		gpu_rebuild_geo_and_lines(need_geo, need_lines, geo_img, lines_img, bounds_changed);
	}

	// Compact sparse GpuKinds only after cooldown consecutive sparse frames, and emit changed kind metadata
	const bool tight_bounds = gpu_tight_bounds_.load(std::memory_order_acquire);
	const int compact_cd = gpu_compact_tight_.load(std::memory_order_acquire) ? 30 : COMPACT_COOLDOWN;
	int64_t total_used = 0;
	for (auto &kv : gpu_kinds_) {
		GpuKind &gk = kv.second;
		if (gpu_want_compact(gk)) {
			gk.shrink_frames++;
			if (gk.shrink_frames >= compact_cd) {
				gpu_compact_kind(gk);
			}
		} else {
			gk.shrink_frames = 0;
		}
		if (tight_bounds) {
			if (gk.used > 0 && (gk.bounds_dirty || !gk.bounds_valid)) {
				const AABB raw = gpu_compute_kind_bounds(gk, nullptr, height_);
				const float vol_old = aabb_volume(gk.bounds);
				const float vol_new = aabb_volume(raw);
				if (!gk.bounds_valid || !gk.bounds.encloses(raw) || vol_old > 4.0f * vol_new + 256.0f) {
					gk.bounds = AABB(raw.position - Vector3(2.0f, 0.0f, 2.0f), raw.size + Vector3(4.0f, 0.0f, 4.0f));
					gk.bounds_valid = true;
				}
				gk.bounds_dirty = false;
			} else if (gk.used <= 0) {
				gk.bounds = AABB();
				gk.bounds_valid = false;
				gk.bounds_dirty = false;
			}
		}
		total_used += gk.used;
		const AABB want_bounds = tight_bounds ? gk.bounds : gpu_bounds_;
		const bool b_diff = gk.top > 0 && want_bounds != gk.sent_bounds;
		if ((gk.base != gk.sent_base || gk.top != gk.sent_top || gk.cap != gk.sent_cap || b_diff) && !(gk.sent_top <= 0 && gk.top == 0)) {
			gk.sent_base = gk.base;
			gk.sent_top = gk.top;
			gk.sent_cap = gk.cap;
			gk.sent_bounds = want_bounds;
			GpuKindDelta kd;
			kd.key = kv.first;
			kd.base = gk.base;
			kd.top = gk.top;
			kd.cap = gk.cap;
			kd.bounds = gk.sent_bounds;
			out.kinds.push_back(kd);
		}
		gk.meta_dirty = false;
	}

	// Optional Band <= mv_max_band MV buffers for moving kinds
	const bool use_mv_uid = gpu_mv_uid_.load(std::memory_order_acquire);
	if (mv_on) {
		std::vector<float> &tmp = gpu_s_mv_tmp_;
		tmp.clear();
		for (auto &kv : gpu_kinds_) {
			const int64_t key = kv.first;
			GpuKind &gk = kv.second;
			const int band = key >= 0 ? int(key / BAND_STEP) : 0;
			if (band > mv_max_band || gk.top <= 0) {
				if (gk.mv_active) {
					gpu_mv_clear_kind_buf(gk, true);
					GpuMvDelta md;
					md.key = key;
					md.n = -1;
					out.mv_kinds.push_back(md);
				}
				continue;
			}
			// Check whether any live primary item in this GpuKind is moving on a drawn line
			bool moving = false;
			for (int s = 0; s < gk.top; ++s) {
				const GpuSlotOwner &ow = gk.owners[size_t(s)];
				if (ow.rec < 0 || ow.copy != 0) {
					continue;
				}
				const ItemRec &r = recs_[size_t(ow.rec)];
				if (!r.live) {
					continue;
				}
				const Entry *e0 = entry_at(r, t0);
				if (!e0 || e0->blk < 0 || size_t(e0->blk) >= blocks_.size()) {
					continue;
				}
				const DBlock &b0 = blocks_[size_t(e0->blk)];
				if (b0.line < 0 || size_t(b0.line) >= drawn_.size() || !drawn_[size_t(b0.line)]) {
					continue;
				}
				const Entry *e1 = entry_at(r, t0 + 1);
				if (!e1 || e1->blk != e0->blk || e1->off != e0->off || place_at(b0, t0) != place_at(b0, t0 + 1)) {
					moving = true;
					break;
				}
			}
			if (!moving) {
				if (gk.mv_active) {
					gpu_mv_clear_kind_buf(gk, true);
					GpuMvDelta md;
					md.key = key;
					md.n = -1;
					out.mv_kinds.push_back(md);
				}
				continue;
			}
			if (gk.mv_uid_active != use_mv_uid && (gk.mv_active || gk.mv_uid_active)) {
				gpu_mv_uid_reset(gk);
				gk.mv_prev_buf.clear();
				gk.mv_prev_is_custom = false;
				gk.mv_last_chg = false;
				gk.mv_hash_ok = false;
			}
			const bool was_active = gk.mv_active;
			const int prev_n = gk.mv_n;
			if (use_mv_uid) {
				if (gk.mv_out_idx.size() < size_t(gk.cap)) {
					gk.mv_out_idx.resize(size_t(gk.cap), -1);
				}
				gk.mv_uid_active = true;
			}
			const int64_t var = key >= 0 ? ((key % BAND_STEP) / VARIANT_STEP) : 0;
			tmp.clear();
			tmp.reserve(size_t(use_mv_uid ? std::max(gk.top, gk.mv_oi_top) : gk.top) * STRIDE);
			int n = 0;
			bool has_box = false;
			Vector3 lo, hi;
			for (int s = 0; s < gk.top; ++s) {
				if (gk.owners[size_t(s)].rec < 0) {
					if (use_mv_uid) {
						gpu_mv_uid_release_slot(gk, s);
					}
					continue;
				}
				const GpuEvalOut ev = gpu_eval_slot(gk.base + s, clk_rel, true);
				if (!ev.valid || ev.hidden) {
					if (use_mv_uid) {
						gpu_mv_uid_release_slot(gk, s);
					}
					continue;
				}
				float *o = nullptr;
				if (use_mv_uid) {
					const int32_t oi = gpu_mv_uid_alloc_oi(gk, s);
					if (size_t(oi + 1) * STRIDE > tmp.size()) {
						tmp.resize(size_t(oi + 1) * STRIDE);
					}
					o = tmp.data() + size_t(oi) * STRIDE;
				} else {
					const size_t at = tmp.size();
					tmp.resize(at + STRIDE);
					o = tmp.data() + at;
					n++;
				}
				const float cs = std::cos(ev.turn);
				const float sn = std::sin(ev.turn);
				o[0] = cs;
				o[1] = 0.0f;
				o[2] = sn;
				o[3] = ev.x;
				o[4] = 0.0f;
				o[5] = 1.0f;
				o[6] = 0.0f;
				o[7] = ev.y;
				o[8] = -sn;
				o[9] = 0.0f;
				o[10] = cs;
				o[11] = ev.z;
				o[12] = float(var) + (ev.copy_k > 0 ? 128.0f : 0.0f);
				o[13] = ev.jitter;
				o[14] = 0.0f;
				o[15] = SHOW_CLOCK;
				if (!has_box) {
					lo = hi = Vector3(ev.x, ev.y, ev.z);
					has_box = true;
				} else {
					lo = Vector3(std::min(lo.x, ev.x), std::min(lo.y, ev.y), std::min(lo.z, ev.z));
					hi = Vector3(std::max(hi.x, ev.x), std::max(hi.y, ev.y), std::max(hi.z, ev.z));
				}
			}
			if (use_mv_uid) {
				n = gk.mv_oi_top;
				if (size_t(n) * STRIDE > tmp.size()) {
					tmp.resize(size_t(n) * STRIDE);
				}
				for (int32_t oi = 0; oi < n; ++oi) {
					const uint8_t st_oi = (size_t(oi) < gk.mv_oi_state.size()) ? gk.mv_oi_state[size_t(oi)] : 0;
					if (st_oi != 1 && st_oi != 4) {
						gpu_mv_write_tombstone(tmp.data() + size_t(oi) * STRIDE);
					}
				}
			}
			const int cap = n == 0 ? 0 : ((n + 255) / 256) * 256;
			const uint8_t front = gk.mv_buf_presented & 1u;
			const uint8_t back = front ^ 1u;
			gk.mv_layout_gen++;
			if (gk.mv_buf[back].size() != int64_t(cap) * STRIDE) {
				gk.mv_buf[back].resize(int64_t(cap) * STRIDE);
			}
			if (cap > 0) {
				float *w = gk.mv_buf[back].ptrw();
				if (!tmp.empty()) {
					std::memcpy(w, tmp.data(), sizeof(float) * tmp.size());
				}
				const size_t rem = size_t(cap) * STRIDE - tmp.size();
				if (rem > 0) {
					std::memset(w + tmp.size(), 0, sizeof(float) * rem);
				}
				gk.mv_bounds = has_box ? AABB(lo, hi - lo).grow(1.0) : AABB();
			} else {
				gk.mv_bounds = AABB();
			}
			gk.mv_buf_gen[back] = gk.mv_layout_gen;
			gk.mv_prev_written_slots.clear();
			const uint64_t hsh = hash_f32_buf(gk.mv_buf[back]);
			const int chg = (gk.mv_hash_ok && hsh == gk.mv_hash && gk.mv_sent_n == n && gk.mv_bounds_sent == gk.mv_bounds) ? 0 : 1;
			if (use_mv_uid) {
				if (chg != 0 && (!was_active || !gk.mv_new_oi_pend.empty() || !gk.mv_free_oi_pend.empty() || prev_n != n)) {
					gpu_mv_uid_build_prev(gk, gk.mv_buf[back].ptr(), n, cap, gk.mv_buf[front], prev_n, was_active);
				} else {
					gk.mv_prev_is_custom = false;
				}
				gpu_mv_uid_promote_and_trim(gk);
			} else {
				gk.mv_prev_is_custom = false;
			}
			gk.mv_n = n;
			gk.mv_cap = cap;
			gk.mv_hash = hsh;
			gk.mv_hash_ok = true;
			gk.mv_sent_n = n;
			gk.mv_bounds_sent = gk.mv_bounds;
			gk.mv_active = true;
			gk.mv_last_chg = (chg != 0);
			if (chg != 0) {
				gk.mv_buf_presented = back;
			}
			GpuMvDelta md;
			md.key = key;
			md.n = n;
			md.cap = cap;
			md.chg = chg;
			md.bounds = gk.mv_bounds;
			md.buf = gk.mv_buf[gk.mv_buf_presented];
			out.mv_kinds.push_back(md);
		}
	} else {
		for (auto &kv : gpu_kinds_) {
			if (kv.second.mv_active) {
				gpu_mv_clear_kind_buf(kv.second, true);
			}
		}
	}
	for (auto it = gpu_kinds_.begin(); it != gpu_kinds_.end();) {
		const GpuKind &gk = it->second;
		if (gk.used <= 0 && gk.top <= 0 && gk.cap <= 0 && gk.sent_top <= 0 && !gk.mv_active && gk.mv_blk_refs.empty()) {
			it = gpu_kinds_.erase(it);
		} else {
			++it;
		}
	}

	Dictionary items_pages = gpu_items_.take_pages();
	Dictionary blocks_pages = gpu_blocks_.take_pages();
	const int64_t us = beltn::now_us() - t_start;
	{
		std::lock_guard<std::mutex> fl(frame_stats_mx_);
		st_gpu_items_pages_dirty_ += int64_t(Array(items_pages[sn_pages_]).size());
		st_gpu_blocks_pages_dirty_ += int64_t(Array(blocks_pages[sn_pages_]).size());
		st_gpu_active_smooth_blks_ = int64_t(gpu_smooth_blks_.size());
		st_gpu_active_smooth_recs_ = int64_t(gpu_synth_blks_.size());
		gpu_snapshot_table_stats_locked();
		st_drawn_ = total_used;
		st_eval_us_ += us;
		st_frames_++;
		st_frame_max_us_ = std::max(st_frame_max_us_, us);
		st_frames_over1_ += us > 1000 ? 1 : 0;
	}

	out.valid = true;
	out.skipped = false;
	out.force_clear = gpu_force_clear_pending_;
	gpu_force_clear_pending_ = false;
	out.base = gpu_base_;
	out.clock_rel = double(clk_rel);
	out.height = double(height_);
	out.pts_start = gpu_pts_start_;
	out.line_count = gpu_lines_count_;
	out.items_pages = items_pages;
	out.blocks_pages = blocks_pages;
	out.lines_img = lines_img;
	out.geo_img = geo_img;
	out.bounds = gpu_bounds_;
	out.bounds_changed = bounds_changed;
	out.tight_bounds = tight_bounds;
	out.drawn_items = total_used;
	out.rebanded = rebanded;
	out.reset_gen = gpu_reset_gen_;
	if (!gpu_deferred_band_keys_tmp_.empty()) {
		out.deferred_band_keys.assign(gpu_deferred_band_keys_tmp_.begin(), gpu_deferred_band_keys_tmp_.end());
	}
	out.meta.cap_tick = cap_tick_.load(std::memory_order_acquire);
	out.meta.snap_epoch = snap_epoch_;
	return true;
}

Dictionary BeltLinesDrawNative::gpu_frame(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band) {
	gpu_sync_fastpath_meta();
	{
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		gpu_pipe_applied_ = false;
	}
	GpuStagedFrame st;
	Dictionary out;
	if (!gpu_frame_core(lines, drawn, mv_on, mv_max_band, st) || !st.valid) {
		return out;
	}
	if (st.skipped) {
		out["skipped"] = true;
		return out;
	}
	if (st.empty) {
		out["skipped"] = false;
		out["empty"] = true;
		return out;
	}
	Array kinds_out;
	for (const GpuKindDelta &kd : st.kinds) {
		Array e;
		e.push_back(kd.key);
		e.push_back(kd.base);
		e.push_back(kd.top);
		e.push_back(kd.cap);
		e.push_back(kd.bounds);
		kinds_out.push_back(e);
	}
	Array mv_out;
	for (const GpuMvDelta &md : st.mv_kinds) {
		Array e;
		e.push_back(md.key);
		e.push_back(md.n);
		e.push_back(md.cap);
		e.push_back(md.chg);
		e.push_back(md.bounds);
		mv_out.push_back(e);
	}
	out["skipped"] = false;
	out["base"] = st.base;
	out["clock_rel"] = st.clock_rel;
	out["height"] = st.height;
	out["pts_start"] = st.pts_start;
	out["line_count"] = st.line_count;
	out["items_pages"] = st.items_pages;
	out["blocks_pages"] = st.blocks_pages;
	out["lines_img"] = st.lines_img.is_valid() ? Variant(st.lines_img) : Variant();
	out["geo_img"] = st.geo_img.is_valid() ? Variant(st.geo_img) : Variant();
	out["kinds"] = kinds_out;
	out["bounds"] = st.bounds;
	out["bounds_changed"] = st.bounds_changed;
	out["mv_kinds"] = mv_out;
	out["drawn_items"] = st.drawn_items;
	out["rebanded"] = st.rebanded;
	out["reset_gen"] = st.reset_gen;
	return out;
}

void BeltLinesDrawNative::record_requeue_locked(const GpuStagedFrame &dropped) {
	if (dropped.force_clear) {
		gpu_requeue_.has_pending = true;
		gpu_requeue_.force_clear = true;
	}
	if (!dropped.valid || dropped.skipped || dropped.empty) {
		return;
	}
	gpu_requeue_.has_pending = true;
	if (bool(dropped.items_pages.get(sn_all_, false))) {
		gpu_requeue_.items_all = true;
	} else {
		Array list = dropped.items_pages.get(sn_pages_, Array());
		for (int64_t i = 0; i < list.size(); ++i) {
			Array e = list[i];
			if (e.size() >= 1) {
				gpu_requeue_.items_pages.push_back(int(e[0]));
			}
		}
	}
	if (bool(dropped.blocks_pages.get(sn_all_, false))) {
		gpu_requeue_.blocks_all = true;
	} else {
		Array list = dropped.blocks_pages.get(sn_pages_, Array());
		for (int64_t i = 0; i < list.size(); ++i) {
			Array e = list[i];
			if (e.size() >= 1) {
				gpu_requeue_.blocks_pages.push_back(int(e[0]));
			}
		}
	}
	if (dropped.lines_img.is_valid()) {
		gpu_requeue_.lines_dirty = true;
	}
	if (dropped.geo_img.is_valid()) {
		gpu_requeue_.geo_dirty = true;
	}
	if (!dropped.kinds.empty()) {
		gpu_requeue_.kinds_dirty = true;
		for (const GpuKindDelta &kd : dropped.kinds) {
			gpu_requeue_.kind_keys.push_back(kd.key);
		}
	}
	if (!dropped.mv_kinds.empty()) {
		gpu_requeue_.mv_dirty = true;
	}
	if (dropped.truth_delta) {
		gpu_requeue_.truth_full = true;
	}
	st_gpu_requeues_++;
}

void BeltLinesDrawNative::drain_requeue_locked() {
	GpuPendingRequeue rq;
	{
		std::lock_guard<std::mutex> glk(gpu_staged_mx_);
		if (!gpu_requeue_.has_pending) {
			return;
		}
		rq = std::move(gpu_requeue_);
		gpu_requeue_.clear();
	}
	if (rq.force_clear) {
		gpu_force_clear_pending_ = true;
	}
	if (rq.items_all) {
		gpu_items_.all_dirty = true;
	} else {
		for (int p : rq.items_pages) {
			gpu_items_.mark(p);
		}
	}
	if (rq.blocks_all) {
		gpu_blocks_.all_dirty = true;
	} else {
		for (int p : rq.blocks_pages) {
			gpu_blocks_.mark(p);
		}
	}
	if (rq.geo_dirty) {
		gpu_geo_gen_sent_ = -1;
	}
	if (rq.lines_dirty) {
		gpu_lines_drawn_.clear();
	}
	if (rq.kinds_dirty || rq.items_all) {
		if (rq.items_all) {
			for (auto &kv : gpu_kinds_) {
				kv.second.sent_cap = -1;
				if (kv.second.top == 0 && kv.second.sent_top == 0) {
					kv.second.sent_top = 1;
				}
			}
		} else {
			for (int64_t k : rq.kind_keys) {
				auto it = gpu_kinds_.find(k);
				if (it != gpu_kinds_.end()) {
					it->second.sent_cap = -1;
					if (it->second.top == 0 && it->second.sent_top == 0) {
						it->second.sent_top = 1;
					}
				}
			}
		}
	}
	if (rq.mv_dirty) {
		for (auto &kv : gpu_kinds_) {
			kv.second.mv_sent_n = -1;
			kv.second.mv_hash_ok = false;
		}
	}
	if (rq.truth_full) {
		gpu_truth_tbl_seeded_ = false;
	}
}

bool BeltLinesDrawNative::gpu_stage_frame(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band) {
	return gpu_stage_frame_meta_cfg(lines, drawn, mv_on, mv_max_band, Vector3(0.0f, 0.0f, -1.0f), nullptr);
}

bool BeltLinesDrawNative::gpu_stage_frame_meta(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band, const Vector3 &req_square) {
	return gpu_stage_frame_meta_cfg(lines, drawn, mv_on, mv_max_band, req_square, nullptr);
}

bool BeltLinesDrawNative::gpu_stage_frame_meta_cfg(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band,
		const Vector3 &req_square, const FrameCfg *job_cfg) {
	GpuStagedFrame st;
	const bool ok = gpu_frame_core_cfg(lines, drawn, mv_on, mv_max_band, req_square, job_cfg, st);
	st.meta.req_tick = drawn;
	if (!gpu_job_cfg_.load(std::memory_order_acquire) || !snap_gpu_on() || st.empty) {
		st.meta.req_square = req_square;
	}
	std::lock_guard<std::mutex> glk(gpu_staged_mx_);
	const int max_q = (pipe_depth_ == 0) ? 1 : 2;
	while (gpu_stage_queued_ >= max_q) {
		GpuStagedFrame &evict = gpu_staged_[gpu_stage_read_idx_];
		if ((evict.valid && !evict.skipped && !evict.empty) || evict.force_clear) {
			record_requeue_locked(evict);
		}
		evict = GpuStagedFrame();
		gpu_stage_read_idx_ = (gpu_stage_read_idx_ + 1) & 1;
		gpu_stage_queued_--;
	}
	const bool res = ok && st.valid && !st.skipped;
	gpu_staged_[gpu_stage_write_idx_] = std::move(st);
	gpu_stage_write_idx_ = (gpu_stage_write_idx_ + 1) & 1;
	gpu_stage_queued_++;
	return res;
}

void BeltLinesDrawNative::gpu_worker_loop() {
	tls_in_gpu_worker = true;
	for (;;) {
		PackedInt64Array lines;
		double drawn = 0.0;
		bool mv_on = false;
		int mv_max_band = 0;
		Vector3 req_square;
		bool has_job_cfg = false;
		FrameCfg job_cfg;
		{
			std::unique_lock<std::mutex> wl(gpu_worker_mx_);
			gpu_worker_cv_.wait(wl, [&]() { return gpu_worker_stop_req_ || gpu_worker_has_job_; });
			if (gpu_worker_stop_req_) {
				gpu_worker_busy_ = false;
				gpu_worker_has_job_ = false;
				gpu_worker_has_cfg_ = false;
				gpu_worker_cv_.notify_all();
				break;
			}
			lines = gpu_worker_lines_;
			drawn = gpu_worker_drawn_;
			mv_on = gpu_worker_mv_on_;
			mv_max_band = gpu_worker_mv_max_band_;
			req_square = gpu_worker_req_square_;
			has_job_cfg = gpu_worker_has_cfg_;
			if (has_job_cfg) {
				job_cfg = gpu_worker_cfg_;
			}
			gpu_worker_has_job_ = false;
			gpu_worker_has_cfg_ = false;
			gpu_worker_busy_ = true;
		}
		gpu_stage_frame_meta_cfg(lines, drawn, mv_on, mv_max_band, req_square, has_job_cfg ? &job_cfg : nullptr);
		{
			std::lock_guard<std::mutex> wl(gpu_worker_mx_);
			gpu_worker_busy_ = false;
			gpu_worker_lines_.clear();
		}
		gpu_worker_cv_.notify_all();
	}
	tls_in_gpu_worker = false;
}

void BeltLinesDrawNative::gpu_worker_ensure_started() {
	std::lock_guard<std::mutex> wl(gpu_worker_mx_);
	if (!gpu_worker_running_) {
		gpu_worker_stop_req_ = false;
		gpu_worker_has_job_ = false;
		gpu_worker_busy_ = false;
		gpu_worker_running_ = true;
		gpu_worker_thread_ = std::thread(&BeltLinesDrawNative::gpu_worker_loop, this);
	}
}

bool BeltLinesDrawNative::gpu_worker_submit(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band, const Vector3 &req_square) {
	// Drain pending attach & geometry updates on main thread before staging worker runs (never touch tables_mx_ on worker).
	if (pend_attach_has_.load(std::memory_order_acquire)) {
		const bool cur_busy = engine_.is_valid() && engine_->busy();
		bool tgt_busy = false;
		{
			std::lock_guard<std::mutex> al(pend_attach_mx_);
			tgt_busy = pend_attach_eng_.is_valid() && pend_attach_eng_->busy();
		}
		if (!cur_busy && !tgt_busy) {
			std::unique_lock<std::mutex> tl(tables_mx_, std::try_to_lock);
			if (tl.owns_lock()) {
				finish_pending_attach_locked();
				apply_pending_locked();
				refresh_geo();
			}
		}
	}
	if (pend_n_.load(std::memory_order_acquire) > 0 || geo_dirty_.load(std::memory_order_acquire) ||
			geo_keys_pend_.load(std::memory_order_acquire)) {
		std::unique_lock<std::mutex> tl(tables_mx_, std::try_to_lock);
		if (tl.owns_lock()) {
			apply_pending_locked();
			refresh_geo();
		}
	}
	const bool use_job_cfg = gpu_job_cfg_.load(std::memory_order_acquire);
	FrameCfg jcfg;
	if (use_job_cfg) {
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			jcfg = view_cfg_;
		}
		jcfg.seam_hold_on = seam_hold_.load(std::memory_order_acquire);
		if (jcfg.draw_sq_on && req_square.z >= 0.0f) {
			jcfg.draw_sq[0] = req_square.x;
			jcfg.draw_sq[1] = req_square.y;
			jcfg.draw_sq[2] = req_square.z;
		}
	}
	if (gpu_worker_wtp_.load(std::memory_order_acquire) || !snap_gpu_on()) {
		gpu_worker_wait();
		return gpu_stage_frame_meta_cfg(lines, drawn, mv_on, mv_max_band, req_square, use_job_cfg ? &jcfg : nullptr);
	}
	gpu_worker_ensure_started();
	{
		std::lock_guard<std::mutex> wl(gpu_worker_mx_);
		if (gpu_worker_busy_ || gpu_worker_has_job_) {
			return false;
		}
		gpu_worker_lines_ = lines;
		gpu_worker_drawn_ = drawn;
		gpu_worker_mv_on_ = mv_on;
		gpu_worker_mv_max_band_ = mv_max_band;
		gpu_worker_req_square_ = req_square;
		gpu_worker_has_cfg_ = use_job_cfg;
		if (use_job_cfg) {
			gpu_worker_cfg_ = std::move(jcfg);
		}
		gpu_worker_has_job_ = true;
	}
	gpu_worker_cv_.notify_one();
	return true;
}

bool BeltLinesDrawNative::gpu_worker_ready() const {
	std::lock_guard<std::mutex> wl(gpu_worker_mx_);
	return !gpu_worker_busy_ && !gpu_worker_has_job_;
}

void BeltLinesDrawNative::gpu_worker_wait() {
	std::unique_lock<std::mutex> wl(gpu_worker_mx_);
	gpu_worker_cv_.wait(wl, [&]() { return !gpu_worker_running_ || (!gpu_worker_busy_ && !gpu_worker_has_job_); });
}

void BeltLinesDrawNative::gpu_worker_stop() {
	{
		std::lock_guard<std::mutex> wl(gpu_worker_mx_);
		if (!gpu_worker_running_ && !gpu_worker_thread_.joinable()) {
			return;
		}
		gpu_worker_stop_req_ = true;
		gpu_worker_has_job_ = false;
	}
	gpu_worker_cv_.notify_all();
	if (gpu_worker_thread_.joinable()) {
		gpu_worker_thread_.join();
	}
	{
		std::lock_guard<std::mutex> wl(gpu_worker_mx_);
		gpu_worker_running_ = false;
		gpu_worker_stop_req_ = false;
		gpu_worker_busy_ = false;
		gpu_worker_lines_.clear();
	}
}

void BeltLinesDrawNative::gpu_clear_staged() {
	std::lock_guard<std::mutex> glk(gpu_staged_mx_);
	for (int i = 0; i < 2; ++i) {
		GpuStagedFrame &evict = gpu_staged_[i];
		if ((evict.valid && !evict.skipped && !evict.empty) || evict.force_clear) {
			record_requeue_locked(evict);
		}
		evict = GpuStagedFrame();
	}
	gpu_stage_write_idx_ = 0;
	gpu_stage_read_idx_ = 0;
	gpu_stage_queued_ = 0;
}

void BeltLinesDrawNative::set_gpu_max_layers(int64_t n) {
	std::lock_guard<std::mutex> lk(tables_mx_);
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);
	gpu_max_layers_ = int(std::max<int64_t>(0, std::min<int64_t>(n, 1 << 20)));
	gpu_apply_start_headroom();
	std::lock_guard<std::mutex> fl(frame_stats_mx_);
	gpu_snapshot_table_stats_locked();
}

void BeltLinesDrawNative::gpu_queue_pending_band_key(int64_t key) {
	if (gpu_up_pending_band_set_.insert(key).second) {
		gpu_up_pending_band_queue_.push_back(key);
	}
}

void BeltLinesDrawNative::gpu_erase_pending_band_key(int64_t key) {
	gpu_up_pending_band_set_.erase(key);
	gpu_up_kicked_band_keys_.erase(key);
}

void BeltLinesDrawNative::gpu_clear_pending_band_keys() {
	gpu_up_pending_band_set_.clear();
	gpu_up_pending_band_queue_.clear();
	gpu_up_kicked_band_keys_.clear();
}

bool BeltLinesDrawNative::gpu_upload_tex_array_checked(const Dictionary &dict, Ref<Texture2DArray> &tex,
		const StringName &param_name, int64_t &out_bytes, bool is_items) {
	Array list = dict.get(sn_pages_, Array());
	if (list.is_empty()) {
		return true;
	}
	auto refuse = [&]() {
		st_gpu_upload_refused_.fetch_add(1, std::memory_order_relaxed);
		std::lock_guard<std::mutex> glk(gpu_staged_mx_);
		gpu_requeue_.has_pending = true;
		if (is_items) {
			gpu_requeue_.items_all = true;
		} else {
			gpu_requeue_.blocks_all = true;
		}
	};
	const bool all = bool(dict.get(sn_all_, false));
	if (all) {
		const int64_t cap_n = list.size();
		TypedArray<Image> images;
		images.resize(cap_n);
		int exp_w = -1;
		int exp_h = -1;
		Image::Format exp_fmt = Image::FORMAT_RGBAF;
		int64_t up = 0;
		for (int64_t i = 0; i < cap_n; ++i) {
			Array e = list[i];
			if (e.size() < 2) {
				refuse();
				return false;
			}
			const int layer = int(e[0]);
			Ref<Image> img = e[1];
			if (layer != int(i) || img.is_null() || img->is_empty()) {
				refuse();
				return false;
			}
			if (exp_w < 0) {
				exp_w = img->get_width();
				exp_h = img->get_height();
				exp_fmt = img->get_format();
			} else if (img->get_width() != exp_w || img->get_height() != exp_h || img->get_format() != exp_fmt) {
				refuse();
				return false;
			}
			images[i] = img;
			up += img->get_data_size();
		}
		if (cap_n <= 0) {
			return true;
		}
		tex.instantiate();
		const Error err = tex->create_from_images(images);
		if (err != OK) {
			tex.unref();
			refuse();
			return false;
		}
		RenderingServer *rs = RenderingServer::get_singleton();
		if (rs != nullptr) {
			rs->global_shader_parameter_set(param_name, tex);
		}
		out_bytes += up;
		return true;
	}
	if (tex.is_null()) {
		refuse();
		return false;
	}
	const int layers = tex->get_layers();
	const int tw = tex->get_width();
	const int th = tex->get_height();
	const Image::Format tfmt = tex->get_format();
	for (int64_t i = 0; i < list.size(); ++i) {
		Array e = list[i];
		if (e.size() < 2) {
			refuse();
			return false;
		}
		const int layer = int(e[0]);
		Ref<Image> img = e[1];
		if (img.is_null() || img->is_empty() || layer < 0 || layer >= layers ||
				img->get_width() != tw || img->get_height() != th || img->get_format() != tfmt) {
			refuse();
			return false;
		}
	}
	int64_t up = 0;
	for (int64_t i = 0; i < list.size(); ++i) {
		Array e = list[i];
		const int layer = int(e[0]);
		Ref<Image> img = e[1];
		tex->update_layer(img, layer);
		up += img->get_data_size();
	}
	out_bytes += up;
	return true;
}

void BeltLinesDrawNative::gpu_upload_reset(Object *cards_obj, bool clear_shader_params) {
	gpu_sync_fastpath_meta();
	if (cards_obj != nullptr) {
		if (gpu_up_mv_was_on_) {
			cards_obj->call(sn_restore_records_);
		}
		const AABB empty_box;
		for (const auto &kv : gpu_up_active_keys_) {
			cards_obj->call(sn_put_records_, kv.first, 0, 0, 0, empty_box);
		}
	}
	gpu_up_active_keys_.clear();
	gpu_up_active_metas_.clear();
	gpu_up_mv_sent_.clear();
	gpu_up_mv_was_on_ = false;
	gpu_up_bounds_ = AABB();
	gpu_up_gh_lo_ = 0.0;
	gpu_up_gh_hi_ = 0.0;
	gpu_up_reset_gen_sent_ = -1;
	gpu_up_has_params_ = false;
	gpu_up_cards_epoch_ = -1;
	gpu_up_kinds_sent_.clear();
	gpu_clear_pending_band_keys();
	gpu_shadow_.clear();
	{
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		gpu_presented_tbl_.clear();
		gpu_presented_meta_ = StagedMeta();
		gpu_presented_snap_.reset();
		gpu_presented_gsnap_.reset();
		gpu_presented_drawn_mask_.clear();
		gpu_pipe_applied_ = false;
	}
	{
		std::lock_guard<std::mutex> rl(gpu_ready_mx_);
		gpu_ready_band_keys_.clear();
		gpu_ready_gen_.fetch_add(1, std::memory_order_release);
	}
	gpu_up_items_tex_.unref();
	gpu_up_blocks_tex_.unref();
	gpu_up_lines_tex_.unref();
	gpu_up_geo_tex_.unref();
	if (clear_shader_params) {
		gpu_up_last_params_ = Vector4(0.0f, 0.0f, 0.0f, 0.0f);
		gpu_up_has_params_ = true;
		RenderingServer *rs = RenderingServer::get_singleton();
		if (rs != nullptr) {
			rs->global_shader_parameter_set(sn_f3d_v2_params_, gpu_up_last_params_);
			rs->global_shader_parameter_set(sn_f3d_v2_items_, Variant());
			rs->global_shader_parameter_set(sn_f3d_v2_blocks_, Variant());
			rs->global_shader_parameter_set(sn_f3d_v2_lines_, Variant());
			rs->global_shader_parameter_set(sn_f3d_v2_geo_, Variant());
		}
	}
}

Dictionary BeltLinesDrawNative::gpu_apply_staged(Object *cards_obj, bool want_mv, int mv_band, double gh_lo, double gh_hi) {
	gpu_sync_fastpath_meta();
	GpuStagedFrame st;
	{
		std::lock_guard<std::mutex> glk(gpu_staged_mx_);
		if (gpu_stage_queued_ > 0) {
			st = std::move(gpu_staged_[gpu_stage_read_idx_]);
			gpu_staged_[gpu_stage_read_idx_] = GpuStagedFrame();
			gpu_stage_read_idx_ = (gpu_stage_read_idx_ + 1) & 1;
			gpu_stage_queued_--;
		}
	}
	Dictionary out;
	if (cards_obj == nullptr || !st.valid || st.skipped) {
		if ((st.valid && !st.skipped && !st.empty) || st.force_clear) {
			std::lock_guard<std::mutex> glk(gpu_staged_mx_);
			record_requeue_locked(st);
		}
		out["ok"] = false;
		out["skipped"] = st.skipped;
		return out;
	}
	if (st.empty) {
		bool rst = false;
		if (st.force_clear) {
			gpu_upload_reset(cards_obj, true);
			rst = true;
		}
		out["ok"] = false;
		out["skipped"] = false;
		out["empty"] = true;
		out["reset_triggered"] = rst;
		return out;
	}
	const bool reset_triggered = (gpu_up_reset_gen_sent_ >= 0 && st.reset_gen != gpu_up_reset_gen_sent_) || st.force_clear;
	if (reset_triggered) {
		gpu_upload_reset(cards_obj, false);
	}

	int64_t up_bytes = 0;
	const bool items_ok = gpu_upload_tex_array_checked(st.items_pages, gpu_up_items_tex_, sn_f3d_v2_items_, up_bytes, true);
	const bool blocks_ok = gpu_upload_tex_array_checked(st.blocks_pages, gpu_up_blocks_tex_, sn_f3d_v2_blocks_, up_bytes, false);
	if (!items_ok || !blocks_ok) {
		{
			std::lock_guard<std::mutex> glk(gpu_staged_mx_);
			record_requeue_locked(st);
			if (!items_ok) {
				gpu_requeue_.items_all = true;
			}
			if (!blocks_ok) {
				gpu_requeue_.blocks_all = true;
			}
		}
		out["ok"] = false;
		out["skipped"] = false;
		out["upload_refused"] = true;
		out["reset_triggered"] = reset_triggered;
		return out;
	}
	gpu_up_reset_gen_sent_ = st.reset_gen;
	RenderingServer *rs = RenderingServer::get_singleton();
	if (st.lines_img.is_valid() && !st.lines_img->is_empty()) {
		up_bytes += st.lines_img->get_data_size();
		if (gpu_up_lines_tex_.is_valid() &&
				gpu_up_lines_tex_->get_width() == st.lines_img->get_width() &&
				gpu_up_lines_tex_->get_height() == st.lines_img->get_height()) {
			gpu_up_lines_tex_->update(st.lines_img);
		} else {
			gpu_up_lines_tex_ = ImageTexture::create_from_image(st.lines_img);
			if (rs != nullptr) {
				rs->global_shader_parameter_set(sn_f3d_v2_lines_, gpu_up_lines_tex_);
			}
		}
	}
	if (st.geo_img.is_valid() && !st.geo_img->is_empty()) {
		up_bytes += st.geo_img->get_data_size();
		if (gpu_up_geo_tex_.is_valid() &&
				gpu_up_geo_tex_->get_width() == st.geo_img->get_width() &&
				gpu_up_geo_tex_->get_height() == st.geo_img->get_height()) {
			gpu_up_geo_tex_->update(st.geo_img);
		} else {
			gpu_up_geo_tex_ = ImageTexture::create_from_image(st.geo_img);
			if (rs != nullptr) {
				rs->global_shader_parameter_set(sn_f3d_v2_geo_, gpu_up_geo_tex_);
			}
		}
	}
	const Vector4 params(float(st.clock_rel), float(st.height), float(st.pts_start), float(st.line_count));
	if (!gpu_up_has_params_ || params != gpu_up_last_params_) {
		gpu_up_last_params_ = params;
		gpu_up_has_params_ = true;
		if (rs != nullptr) {
			rs->global_shader_parameter_set(sn_f3d_v2_params_, params);
		}
	}

	const AABB bounds = grow_bounds_y(st.bounds, gh_lo, gh_hi);
	const bool bounds_changed = st.bounds_changed || (bounds.has_volume() && bounds != gpu_up_bounds_);
	if (bounds_changed) {
		gpu_up_bounds_ = bounds;
	}

	const int64_t cur_epoch = int64_t(cards_obj->get(sn_epoch_));
	const bool epoch_reset = (cur_epoch != gpu_up_cards_epoch_);
	if (epoch_reset) {
		gpu_up_cards_epoch_ = cur_epoch;
		gpu_up_kinds_sent_.clear();
		gpu_up_mv_sent_.clear();
		gpu_clear_pending_band_keys();
		{
			std::lock_guard<std::mutex> rl(gpu_ready_mx_);
			gpu_ready_band_keys_.clear();
			gpu_ready_gen_.fetch_add(1, std::memory_order_release);
		}
		for (const auto &kv : gpu_up_active_keys_) {
			gpu_queue_pending_band_key(kv.first);
		}
	}
	{
		std::lock_guard<std::mutex> rl(gpu_ready_mx_);
		gpu_band_readiness_active_ = true;
	}

	cards_obj->set(sn_mv_mode_, want_mv);
	cards_obj->set(sn_mv_max_band_, mv_band);
	if (gpu_up_mv_was_on_ && !want_mv) {
		gpu_up_mv_was_on_ = false;
		cards_obj->call(sn_restore_records_);
	}

	const bool tight_bounds = st.tight_bounds;
	const bool gh_changed = (gh_lo != gpu_up_gh_lo_ || gh_hi != gpu_up_gh_hi_);
	gpu_up_gh_lo_ = gh_lo;
	gpu_up_gh_hi_ = gh_hi;
	std::unordered_set<int64_t> sent_now;

	Array undressed;
	Array kind_metas;
	bool band_newly_ready = false;
	for (const GpuKindDelta &kd : st.kinds) {
		const int64_t base_id = item_of_key(kd.key);
		if (!ensure_kind_info(cards_obj, gpu_up_kinds_sent_, base_id)) {
			undressed.push_back(base_id);
		}
		const AABB kb = (tight_bounds && kd.bounds.has_volume()) ? grow_bounds_y(kd.bounds, gh_lo, gh_hi) : gpu_up_bounds_;
		cards_obj->call(sn_put_records_, kd.key, kd.base, kd.top, kd.cap, kb);
		if (kd.top > 0) {
			gpu_up_active_keys_[kd.key] = true;
			gpu_up_active_metas_[kd.key] = kd;
			sent_now.insert(kd.key);
			const bool key_ready = bool(cards_obj->call(sn_dressed_, kd.key));
			{
				std::lock_guard<std::mutex> rl(gpu_ready_mx_);
				if (key_ready) {
					if (gpu_ready_band_keys_.insert(kd.key).second) {
						band_newly_ready = true;
					}
				} else {
					gpu_ready_band_keys_.erase(kd.key);
				}
			}
			if (key_ready) {
				gpu_erase_pending_band_key(kd.key);
			} else {
				gpu_queue_pending_band_key(kd.key);
			}
		} else {
			gpu_up_active_keys_.erase(kd.key);
			gpu_up_active_metas_.erase(kd.key);
		}
		Array km;
		km.push_back(kd.key);
		km.push_back(kd.base);
		km.push_back(kd.top);
		km.push_back(kd.cap);
		km.push_back(kb);
		kind_metas.push_back(km);
	}
	if (epoch_reset && !gpu_up_active_metas_.empty()) {
		for (const auto &kv : gpu_up_active_metas_) {
			if (sent_now.count(kv.first) > 0) {
				continue;
			}
			const GpuKindDelta &kd = kv.second;
			if (kd.top <= 0) {
				continue;
			}
			const int64_t base_id = item_of_key(kd.key);
			if (!ensure_kind_info(cards_obj, gpu_up_kinds_sent_, base_id)) {
				undressed.push_back(base_id);
			}
			const AABB kb = (tight_bounds && kd.bounds.has_volume()) ? grow_bounds_y(kd.bounds, gh_lo, gh_hi) : gpu_up_bounds_;
			cards_obj->call(sn_put_records_, kd.key, kd.base, kd.top, kd.cap, kb);
			sent_now.insert(kd.key);
			const bool key_ready = bool(cards_obj->call(sn_dressed_, kd.key));
			{
				std::lock_guard<std::mutex> rl(gpu_ready_mx_);
				if (key_ready) {
					if (gpu_ready_band_keys_.insert(kd.key).second) {
						band_newly_ready = true;
					}
				} else {
					gpu_ready_band_keys_.erase(kd.key);
				}
			}
			if (key_ready) {
				gpu_erase_pending_band_key(kd.key);
			} else {
				gpu_queue_pending_band_key(kd.key);
			}
			Array km;
			km.push_back(kd.key);
			km.push_back(kd.base);
			km.push_back(kd.top);
			km.push_back(kd.cap);
			km.push_back(kb);
			kind_metas.push_back(km);
		}
	}
	for (int64_t dk : st.deferred_band_keys) {
		gpu_queue_pending_band_key(dk);
	}
	if (!gpu_up_pending_band_queue_.empty()) {
		const bool has_prep = cards_obj->has_method(sn_prepare_band_key_);
		std::vector<int64_t> done_keys;
		std::vector<int64_t> deferred_back;
		const int64_t prep_t0 = beltn::now_us();
		const size_t q_max = gpu_up_pending_band_queue_.size();
		size_t q_visited = 0;
		int new_kicks = 0;
		while (!gpu_up_pending_band_queue_.empty() && q_visited < q_max) {
			const int64_t pk = gpu_up_pending_band_queue_.front();
			gpu_up_pending_band_queue_.pop_front();
			q_visited++;
			if (gpu_up_pending_band_set_.count(pk) == 0) {
				continue;
			}
			const bool already_kicked = !has_prep || gpu_up_kicked_band_keys_.count(pk) > 0;
			if (!already_kicked && (new_kicks >= 2 || (new_kicks > 0 && beltn::now_us() - prep_t0 >= 500))) {
				deferred_back.push_back(pk);
				continue;
			}
			if (!already_kicked) {
				gpu_up_kicked_band_keys_.insert(pk);
				new_kicks++;
			}
			const bool ready = has_prep ? bool(cards_obj->call(sn_prepare_band_key_, pk)) : bool(cards_obj->call(sn_dressed_, pk));
			if (ready) {
				done_keys.push_back(pk);
			} else {
				deferred_back.push_back(pk);
			}
			if (beltn::now_us() - prep_t0 >= 500 && new_kicks >= 1) {
				break;
			}
		}
		for (int64_t pk : deferred_back) {
			if (gpu_up_pending_band_set_.count(pk) > 0) {
				gpu_up_pending_band_queue_.push_back(pk);
			}
		}
		if (!done_keys.empty()) {
			{
				std::lock_guard<std::mutex> rl(gpu_ready_mx_);
				for (int64_t pk : done_keys) {
					if (gpu_ready_band_keys_.insert(pk).second) {
						band_newly_ready = true;
					}
				}
				if (band_newly_ready) {
					gpu_ready_gen_.fetch_add(1, std::memory_order_release);
				}
			}
			for (int64_t pk : done_keys) {
				gpu_erase_pending_band_key(pk);
			}
		}
	}
	if (band_newly_ready) {
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			view_cfg_.lod_thresh_gen++;
		}
		gpu_lod_thresh_dirty_.store(true, std::memory_order_release);
	}
	if (tight_bounds) {
		if ((gh_changed || bounds_changed) && !gpu_up_active_metas_.empty()) {
			for (const auto &kv : gpu_up_active_metas_) {
				if (sent_now.count(kv.first) > 0) {
					continue;
				}
				const GpuKindDelta &kd = kv.second;
				if (!gh_changed && kd.bounds.has_volume()) {
					continue;
				}
				const AABB kb = kd.bounds.has_volume() ? grow_bounds_y(kd.bounds, gh_lo, gh_hi) : gpu_up_bounds_;
				cards_obj->call(sn_put_records_, kd.key, kd.base, kd.top, kd.cap, kb);
			}
		}
	} else if (bounds_changed && !gpu_up_active_keys_.empty()) {
		cards_obj->call(sn_set_bounds_, gpu_up_bounds_);
	}

	if (want_mv) {
		gpu_up_mv_was_on_ = true;
		for (const GpuMvDelta &md : st.mv_kinds) {
			if (md.n < 0) {
				cards_obj->call(sn_restore_kind_, md.key);
				gpu_up_mv_sent_.erase(md.key);
			} else {
				const AABB mb = md.bounds.has_volume() ? grow_bounds_y(md.bounds, gh_lo, gh_hi) : gpu_up_bounds_;
				auto sit = gpu_up_mv_sent_.find(md.key);
				if (md.chg == 0 && sit != gpu_up_mv_sent_.end() &&
						sit->second.n == md.n && sit->second.cap == md.cap &&
						sit->second.bounds == mb && sit->second.epoch == cur_epoch) {
					continue;
				}
				cards_obj->call(sn_put_mv_, md.key, md.buf, md.n, md.cap, mb, false, md.chg);
				gpu_up_mv_sent_[md.key] = { md.n, md.cap, mb, cur_epoch };
			}
		}
	}

	if (gpu_shadow_on_.load(std::memory_order_acquire) || gpu_audit_mode_ != GPU_AUDIT_OFF) {
		gpu_shadow_update_from_staged(st, params, gpu_audit_mode_ != GPU_AUDIT_OFF ? cards_obj : nullptr, items_ok, blocks_ok);
	} else {
		gpu_shadow_.valid = false;
	}
	{
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		if (gpu_presented_truth_.load(std::memory_order_acquire)) {
			if (st.truth_delta) {
				gpu_presented_tbl_apply_locked(*st.truth_delta, params);
			} else if (gpu_presented_tbl_.valid) {
				// Frame predated truth arming; avoid serving an older frame's table for this presentation.
				gpu_presented_tbl_.valid = false;
			}
		} else {
			gpu_presented_tbl_.clear();
		}
		gpu_presented_meta_ = st.meta;
		gpu_presented_snap_ = st.snap;
		gpu_presented_gsnap_ = st.gsnap;
		gpu_presented_drawn_mask_ = st.drawn_mask;
		gpu_pipe_applied_ = true;
	}

	out["ok"] = true;
	out["up_bytes"] = up_bytes;
	out["rebanded"] = st.rebanded;
	out["reset_gen"] = st.reset_gen;
	out["reset_triggered"] = reset_triggered || epoch_reset;
	out["bounds"] = gpu_up_bounds_;
	out["bounds_changed"] = bounds_changed;
	out["kind_metas"] = kind_metas;
	out["undressed"] = undressed;
	out["presented_tick"] = st.meta.req_tick;
	out["presented_square"] = st.meta.req_square;
	out["cap_tick"] = st.meta.cap_tick;
	out["snap_epoch"] = int64_t(st.meta.snap_epoch);
	return out;
}

void BeltLinesDrawNative::set_gpu_shadow_on(bool on) {
	gpu_shadow_on_.store(on, std::memory_order_release);
	if (!on && gpu_audit_mode_ == GPU_AUDIT_OFF) {
		gpu_shadow_.valid = false;
	}
}

void BeltLinesDrawNative::set_gpu_presented_truth(bool on) {
	gpu_presented_truth_.store(on, std::memory_order_release);
	if (!on) {
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		gpu_presented_tbl_.clear();
	}
}

void BeltLinesDrawNative::gpu_presented_tbl_apply_locked(const TruthTblDelta &td, const Vector4 &params) {
	if (!td.all_items && (td.reset_gen != gpu_presented_tbl_.reset_gen ||
			td.items_layers != gpu_presented_tbl_.items_layers ||
			td.items_w != gpu_presented_tbl_.items_w ||
			td.items_h != gpu_presented_tbl_.items_h)) {
		gpu_presented_tbl_.valid = false;
		return;
	}
	if (!td.all_blocks && (td.blocks_layers != gpu_presented_tbl_.blocks_layers ||
			td.blocks_w != gpu_presented_tbl_.blocks_w ||
			td.blocks_h != gpu_presented_tbl_.blocks_h)) {
		gpu_presented_tbl_.valid = false;
		return;
	}
	if (td.all_items) {
		gpu_presented_tbl_.items_w = td.items_w;
		gpu_presented_tbl_.items_h = td.items_h;
		gpu_presented_tbl_.items_layers = td.items_layers;
		gpu_presented_tbl_.items_pages.assign(size_t(std::max(0, td.items_layers)), {});
	}
	for (const auto &pg : td.items_pages) {
		if (pg.first >= 0 && size_t(pg.first) < gpu_presented_tbl_.items_pages.size()) {
			gpu_presented_tbl_.items_pages[size_t(pg.first)] = pg.second;
		}
	}
	if (td.all_blocks) {
		gpu_presented_tbl_.blocks_w = td.blocks_w;
		gpu_presented_tbl_.blocks_h = td.blocks_h;
		gpu_presented_tbl_.blocks_layers = td.blocks_layers;
		gpu_presented_tbl_.blocks_pages.assign(size_t(std::max(0, td.blocks_layers)), {});
	}
	for (const auto &pg : td.blocks_pages) {
		if (pg.first >= 0 && size_t(pg.first) < gpu_presented_tbl_.blocks_pages.size()) {
			gpu_presented_tbl_.blocks_pages[size_t(pg.first)] = pg.second;
		}
	}
	if (td.has_lines) {
		gpu_presented_tbl_.lines = td.lines;
	}
	if (td.has_geo) {
		gpu_presented_tbl_.geo = td.geo;
	}
	gpu_presented_tbl_.params = params;
	gpu_presented_tbl_.base = td.base;
	gpu_presented_tbl_.reset_gen = td.reset_gen;
	gpu_presented_tbl_.kinds.clear();
	for (const GpuKindDelta &kd : td.kinds) {
		gpu_presented_tbl_.kinds[kd.key] = kd;
	}
	gpu_presented_tbl_.valid = (gpu_presented_tbl_.base != INT64_MIN &&
			!gpu_presented_tbl_.lines.empty() && !gpu_presented_tbl_.geo.empty());
}

void BeltLinesDrawNative::set_gpu_audit_mode(const String &mode) {
	const String m = mode.strip_edges().to_lower();
	if (m == "strict") {
		gpu_audit_mode_ = GPU_AUDIT_STRICT;
		gpu_shadow_on_.store(true, std::memory_order_release);
	} else if (m == "sample") {
		gpu_audit_mode_ = GPU_AUDIT_SAMPLE;
		gpu_shadow_on_.store(true, std::memory_order_release);
	} else {
		gpu_audit_mode_ = GPU_AUDIT_OFF;
	}
}

String BeltLinesDrawNative::get_gpu_audit_mode() const {
	if (gpu_audit_mode_ == GPU_AUDIT_STRICT) {
		return String("strict");
	}
	if (gpu_audit_mode_ == GPU_AUDIT_SAMPLE) {
		return String("sample");
	}
	return String("off");
}

void BeltLinesDrawNative::gpu_shadow_update_from_staged(const GpuStagedFrame &st, const Vector4 &params,
		Object *cards_obj, bool items_ok, bool blocks_ok) {
	if (!gpu_shadow_on_.load(std::memory_order_acquire) && gpu_audit_mode_ == GPU_AUDIT_OFF) {
		gpu_shadow_.valid = false;
		return;
	}
	auto copy_img_floats = [](const Ref<Image> &img, std::vector<float> &dst) {
		const PackedByteArray bytes = img->get_data();
		const size_t nf = size_t(bytes.size()) / sizeof(float);
		dst.resize(nf);
		if (nf > 0) {
			std::memcpy(dst.data(), bytes.ptr(), nf * sizeof(float));
		}
	};
	if (items_ok) {
		Array list = st.items_pages.get(sn_pages_, Array());
		if (!list.is_empty()) {
			const bool all = bool(st.items_pages.get(sn_all_, false));
			if (all) {
				gpu_shadow_.items_pages.resize(size_t(list.size()));
				gpu_shadow_.items_layers = int(list.size());
				Ref<Image> first = Array(list[0])[1];
				gpu_shadow_.items_w = first->get_width();
				gpu_shadow_.items_h = first->get_height();
				gpu_shadow_.items_fmt = int(first->get_format());
			}
			for (int64_t i = 0; i < list.size(); ++i) {
				Array e = list[i];
				const int layer = int(e[0]);
				Ref<Image> img = e[1];
				if (layer >= 0 && size_t(layer) < gpu_shadow_.items_pages.size()) {
					copy_img_floats(img, gpu_shadow_.items_pages[size_t(layer)]);
				}
			}
		}
	}
	if (blocks_ok) {
		Array list = st.blocks_pages.get(sn_pages_, Array());
		if (!list.is_empty()) {
			const bool all = bool(st.blocks_pages.get(sn_all_, false));
			if (all) {
				gpu_shadow_.blocks_pages.resize(size_t(list.size()));
				gpu_shadow_.blocks_layers = int(list.size());
				Ref<Image> first = Array(list[0])[1];
				gpu_shadow_.blocks_w = first->get_width();
				gpu_shadow_.blocks_h = first->get_height();
				gpu_shadow_.blocks_fmt = int(first->get_format());
			}
			for (int64_t i = 0; i < list.size(); ++i) {
				Array e = list[i];
				const int layer = int(e[0]);
				Ref<Image> img = e[1];
				if (layer >= 0 && size_t(layer) < gpu_shadow_.blocks_pages.size()) {
					copy_img_floats(img, gpu_shadow_.blocks_pages[size_t(layer)]);
				}
			}
		}
	}
	if (st.lines_img.is_valid() && !st.lines_img->is_empty()) {
		copy_img_floats(st.lines_img, gpu_shadow_.lines);
	}
	if (st.geo_img.is_valid() && !st.geo_img->is_empty()) {
		copy_img_floats(st.geo_img, gpu_shadow_.geo);
	}
	gpu_shadow_.params = params;
	gpu_shadow_.base = st.base;
	gpu_shadow_.reset_gen = st.reset_gen;
	gpu_shadow_.kinds = gpu_up_active_metas_;
	gpu_shadow_.cards_mmi_visible.clear();
	gpu_shadow_.cards_mmi_vis_count.clear();
	gpu_shadow_.cards_rec_base.clear();
	gpu_shadow_.cards_rec_n.clear();
	gpu_shadow_.cards_rec_cap.clear();
	gpu_shadow_.cards_mv_active.clear();
	gpu_shadow_.cards_loading.clear();
	if (cards_obj != nullptr) {
		static const StringName sn_rec_params("_record_params");
		static const StringName sn_kinds_d("_kinds");
		static const StringName sn_mv_bufs("_mv_buffers");
		static const StringName sn_loading_d("_loading");
		const Variant rp_v = cards_obj->get(sn_rec_params);
		const Variant kd_v = cards_obj->get(sn_kinds_d);
		const Variant mv_v = cards_obj->get(sn_mv_bufs);
		const Variant ld_v = cards_obj->get(sn_loading_d);
		const Dictionary rec_params = rp_v.get_type() == Variant::DICTIONARY ? Dictionary(rp_v) : Dictionary();
		const Dictionary kinds_dict = kd_v.get_type() == Variant::DICTIONARY ? Dictionary(kd_v) : Dictionary();
		const Dictionary mv_bufs = mv_v.get_type() == Variant::DICTIONARY ? Dictionary(mv_v) : Dictionary();
		const Dictionary loading_dict = ld_v.get_type() == Variant::DICTIONARY ? Dictionary(ld_v) : Dictionary();
		for (const auto &kv : gpu_shadow_.kinds) {
			const int64_t key = kv.first;
			gpu_shadow_.cards_loading[key] = loading_dict.has(key);
			gpu_shadow_.cards_mv_active[key] = mv_bufs.has(key);
			if (rec_params.has(key)) {
				Array rp = rec_params[key];
				if (rp.size() >= 3) {
					gpu_shadow_.cards_rec_base[key] = int(rp[0]);
					gpu_shadow_.cards_rec_n[key] = int(rp[1]);
					gpu_shadow_.cards_rec_cap[key] = int(rp[2]);
				}
			}
			if (kinds_dict.has(key)) {
				MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(kinds_dict[key]);
				if (mmi != nullptr) {
					gpu_shadow_.cards_mmi_visible[key] = mmi->is_visible();
					Ref<MultiMesh> mm = mmi->get_multimesh();
					gpu_shadow_.cards_mmi_vis_count[key] = mm.is_valid() ? mm->get_visible_instance_count() : 0;
				}
			}
		}
	}
	gpu_shadow_.valid = true;
}

Dictionary BeltLinesDrawNative::gpu_audit_uploaded(double drawn_tick) {
	Dictionary out;
	const int64_t refused = st_gpu_upload_refused_.load(std::memory_order_relaxed);
	out["upload_refused_layers"] = refused;
	int64_t items_slot_mismatch = 0;
	int64_t blocks_slot_mismatch = 0;
	int64_t lines_mismatch = 0;
	int64_t geo_mismatch = 0;
	int64_t missing_in_upload = 0;
	int64_t extra_in_upload = 0;
	double pos_err_max = 0.0;
	int64_t kind_mismatch = 0;
	int64_t hidden_by_mmi = 0;

	const bool use_snap = snap_gpu_on();
	std::unique_lock<std::mutex> tlk(tables_mx_, std::defer_lock);
	if (!use_snap) {
		tables_wait();
		tlk.lock();
	}
	std::shared_ptr<const EvalSnap> snap;
	if (use_snap) {
		std::lock_guard<std::mutex> sl(snap_mx_);
		snap = published_snap_;
	}
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);

	if (!gpu_shadow_.valid) {
		out["items_slot_mismatch"] = int64_t(0);
		out["blocks_slot_mismatch"] = int64_t(0);
		out["lines_mismatch"] = int64_t(0);
		out["geo_mismatch"] = int64_t(0);
		out["missing_in_upload"] = int64_t(0);
		out["extra_in_upload"] = int64_t(0);
		out["pos_err_max"] = 0.0;
		out["kind_mismatch"] = int64_t(0);
		out["hidden_by_mmi"] = int64_t(0);
		out["shadow_valid"] = false;
		return out;
	}

	if (drawn_tick < 0.0) {
		drawn_tick = (gpu_shadow_.base != INT64_MIN) ? (double(gpu_shadow_.base) + double(gpu_shadow_.params.x)) : gpu_last_drawn_;
	}

	// Stage 1/2: Compare host gpu_items_ / gpu_blocks_ / gpu_lines_buf_ / gpu_geo_buf_ against uploaded shadow
	const int ip_per = (gpu_shadow_.items_w * gpu_shadow_.items_h) / beltn::TEXELS;
	for (int s = 0; s < gpu_items_.top; ++s) {
		const size_t ho = size_t(s) * beltn::FLOATS;
		if (ho + 15 >= gpu_items_.data.size()) {
			break;
		}
		if (ip_per <= 0) {
			items_slot_mismatch++;
			continue;
		}
		const int layer = s / ip_per;
		if (layer < 0 || size_t(layer) >= gpu_shadow_.items_pages.size()) {
			items_slot_mismatch++;
			continue;
		}
		const size_t so = size_t(s - layer * ip_per) * beltn::FLOATS;
		const std::vector<float> &pg = gpu_shadow_.items_pages[size_t(layer)];
		if (so + 15 >= pg.size() || std::memcmp(&gpu_items_.data[ho], &pg[so], sizeof(float) * beltn::FLOATS) != 0) {
			items_slot_mismatch++;
		}
	}
	const int bp_per = (gpu_shadow_.blocks_w * gpu_shadow_.blocks_h) / beltn::TEXELS;
	for (int b = 0; b < gpu_blocks_.top; ++b) {
		const size_t ho = size_t(b) * beltn::FLOATS;
		if (ho + 15 >= gpu_blocks_.data.size()) {
			break;
		}
		if (bp_per <= 0) {
			blocks_slot_mismatch++;
			continue;
		}
		const int layer = b / bp_per;
		if (layer < 0 || size_t(layer) >= gpu_shadow_.blocks_pages.size()) {
			blocks_slot_mismatch++;
			continue;
		}
		const size_t so = size_t(b - layer * bp_per) * beltn::FLOATS;
		const std::vector<float> &pg = gpu_shadow_.blocks_pages[size_t(layer)];
		if (so + 15 >= pg.size() || std::memcmp(&gpu_blocks_.data[ho], &pg[so], sizeof(float) * beltn::FLOATS) != 0) {
			blocks_slot_mismatch++;
		}
	}
	for (int l = 0; l < gpu_lines_count_; ++l) {
		const size_t o = size_t(l) * 4;
		if (o + 3 >= gpu_lines_buf_.size() || o + 3 >= gpu_shadow_.lines.size() ||
				std::memcmp(&gpu_lines_buf_[o], &gpu_shadow_.lines[o], sizeof(float) * 4) != 0) {
			lines_mismatch++;
		}
	}
	const size_t geo_texels = gpu_geo_buf_.size() / 4;
	if (gpu_shadow_.geo.size() < gpu_geo_buf_.size()) {
		geo_mismatch += int64_t((gpu_geo_buf_.size() - gpu_shadow_.geo.size()) / 4);
	}
	for (size_t g = 0; g < geo_texels && (g * 4 + 3) < gpu_shadow_.geo.size(); ++g) {
		if (std::memcmp(&gpu_geo_buf_[g * 4], &gpu_shadow_.geo[g * 4], sizeof(float) * 4) != 0) {
			geo_mismatch++;
		}
	}

	// Stage 3/4: Evaluate uploaded shadow slots, compare against expected items & scene-side MMI state
	struct AuditItem {
		int uid20 = 0;
		int64_t kind = 0;
		float x = 0.0f;
		float z = 0.0f;
		bool matched = false;
	};
	std::vector<AuditItem> expected;
	std::vector<AuditItem> uploaded;
	const int64_t t0 = int64_t(std::floor(drawn_tick));
	const float clk_host = float(drawn_tick - double(gpu_base_));
	const float clk_sh = float(drawn_tick - double(gpu_shadow_.base));

	for (const auto &kv : gpu_kinds_) {
		const GpuKind &gk = kv.second;
		const int64_t base_kind = item_of_key(kv.first);
		for (int s = 0; s < gk.top; ++s) {
			const GpuSlotOwner &ow = gk.owners[size_t(s)];
			if (ow.rec < 0 || ow.copy != 0) {
				continue;
			}
			const GpuEvalOut ev = gpu_eval_slot(gk.base + s, clk_host, true);
			if (!ev.valid || ev.hidden) {
				continue;
			}
			int uid20 = 0;
			int64_t exp_kind = base_kind;
			if (use_snap && snap) {
				for (const SnapItem &sit : snap->items) {
					if (sit.rec_idx == ow.rec) {
						uid20 = int(int64_t(sit.uid) & 0xFFFFF);
						const Entry *e0 = skip_dead_snap_item(*snap, sit, entry_at_snap_item(*snap, sit, t0));
						if (e0 && e0->blk >= 0) {
							exp_kind = e0->kind;
						}
						break;
					}
				}
			} else if (!use_snap && size_t(ow.rec) < recs_.size()) {
				const ItemRec &r = recs_[size_t(ow.rec)];
				uid20 = int(int64_t(r.uid) & 0xFFFFF);
				const Entry *e0 = skip_dead(r.hist, entry_at(r, t0));
				if (e0 && e0->blk >= 0) {
					exp_kind = e0->kind;
				}
			}
			expected.push_back({ uid20, exp_kind, ev.x, ev.z, false });
		}
	}

	const bool check_mmi = !gpu_shadow_.cards_rec_base.empty() || !gpu_shadow_.cards_mmi_visible.empty();
	for (const auto &kv : gpu_shadow_.kinds) {
		const int64_t key = kv.first;
		const GpuKindDelta &kd = kv.second;
		if (kd.top <= 0) {
			continue;
		}
		const int64_t up_kind = item_of_key(key);
		bool key_mmi_ok = true;
		if (check_mmi) {
			const bool mv_act = gpu_shadow_.cards_mv_active.count(key) ? gpu_shadow_.cards_mv_active.at(key) : false;
			if (!mv_act) {
				const bool vis = gpu_shadow_.cards_mmi_visible.count(key) ? gpu_shadow_.cards_mmi_visible.at(key) : false;
				const int vcnt = gpu_shadow_.cards_mmi_vis_count.count(key) ? gpu_shadow_.cards_mmi_vis_count.at(key) : 0;
				const int rbase = gpu_shadow_.cards_rec_base.count(key) ? gpu_shadow_.cards_rec_base.at(key) : -1;
				const bool ld = gpu_shadow_.cards_loading.count(key) ? gpu_shadow_.cards_loading.at(key) : false;
				if (!vis || vcnt < kd.top || rbase != kd.base || ld) {
					key_mmi_ok = false;
				}
			}
		}
		for (int s = 0; s < kd.top; ++s) {
			const GpuEvalOut ev = gpu_eval_slot_from_shadow(gpu_shadow_, kd.base + s, clk_sh, true);
			if (!ev.valid || ev.hidden || ev.is_copy) {
				continue;
			}
			if (!key_mmi_ok) {
				hidden_by_mmi++;
			}
			int uid20 = 0;
			if (ip_per > 0) {
				const int abs_s = kd.base + s;
				const int layer = abs_s / ip_per;
				if (layer >= 0 && size_t(layer) < gpu_shadow_.items_pages.size()) {
					const size_t so = size_t(abs_s - layer * ip_per) * beltn::FLOATS;
					const std::vector<float> &pg = gpu_shadow_.items_pages[size_t(layer)];
					if (so + 13 < pg.size()) {
						uid20 = int(std::round(pg[so + 13]));
					}
				}
			}
			uploaded.push_back({ uid20, up_kind, ev.x, ev.z, false });
		}
	}

	for (AuditItem &ex : expected) {
		int best_i = -1;
		double best_d2 = 1e30;
		for (size_t i = 0; i < uploaded.size(); ++i) {
			if (uploaded[i].matched || uploaded[i].uid20 != ex.uid20) {
				continue;
			}
			const double dx = double(uploaded[i].x - ex.x);
			const double dz = double(uploaded[i].z - ex.z);
			const double d2 = dx * dx + dz * dz;
			if (d2 < best_d2) {
				best_d2 = d2;
				best_i = int(i);
			}
		}
		if (best_i < 0) {
			missing_in_upload++;
		} else {
			ex.matched = true;
			uploaded[size_t(best_i)].matched = true;
			const double err = std::sqrt(best_d2);
			if (err > pos_err_max) {
				pos_err_max = err;
			}
			if (uploaded[size_t(best_i)].kind != ex.kind) {
				kind_mismatch++;
			}
		}
	}
	for (const AuditItem &up : uploaded) {
		if (!up.matched) {
			extra_in_upload++;
		}
	}

	{
		std::lock_guard<std::mutex> fl(frame_stats_mx_);
		st_gpu_audit_runs_++;
		if (refused > 0 || items_slot_mismatch > 0 || blocks_slot_mismatch > 0 || lines_mismatch > 0 ||
				geo_mismatch > 0 || missing_in_upload > 0 || extra_in_upload > 0 ||
				kind_mismatch > 0 || hidden_by_mmi > 0 || pos_err_max > 0.01) {
			st_gpu_audit_mismatches_++;
		}
	}

	out["items_slot_mismatch"] = items_slot_mismatch;
	out["blocks_slot_mismatch"] = blocks_slot_mismatch;
	out["lines_mismatch"] = lines_mismatch;
	out["geo_mismatch"] = geo_mismatch;
	out["missing_in_upload"] = missing_in_upload;
	out["extra_in_upload"] = extra_in_upload;
	out["pos_err_max"] = pos_err_max;
	out["kind_mismatch"] = kind_mismatch;
	out["hidden_by_mmi"] = hidden_by_mmi;
	out["shadow_valid"] = true;
	return out;
}

PackedFloat32Array BeltLinesDrawNative::gpu_mv_buf(int64_t key) const {
	if (snap_gpu_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		auto it = gpu_kinds_.find(key);
		return it == gpu_kinds_.end() ? PackedFloat32Array() : it->second.mv_buf[it->second.mv_buf_presented & 1u];
	}
	std::lock_guard<std::mutex> lk(tables_mx_);
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);
	auto it = gpu_kinds_.find(key);
	return it == gpu_kinds_.end() ? PackedFloat32Array() : it->second.mv_buf[it->second.mv_buf_presented & 1u];
}

PackedFloat32Array BeltLinesDrawNative::gpu_mv_prev_buf(int64_t key) const {
	auto pick = [](const GpuKind &gk) -> PackedFloat32Array {
		if (!gk.mv_active) {
			return PackedFloat32Array();
		}
		if (gk.mv_prev_is_custom) {
			return gk.mv_prev_buf;
		}
		const uint8_t idx = gk.mv_last_chg ? uint8_t((gk.mv_buf_presented ^ 1u) & 1u) : uint8_t(gk.mv_buf_presented & 1u);
		return gk.mv_buf[idx];
	};
	if (snap_gpu_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		auto it = gpu_kinds_.find(key);
		return it == gpu_kinds_.end() ? PackedFloat32Array() : pick(it->second);
	}
	std::lock_guard<std::mutex> lk(tables_mx_);
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);
	auto it = gpu_kinds_.find(key);
	return it == gpu_kinds_.end() ? PackedFloat32Array() : pick(it->second);
}

// ------------------------------------------------------------------ truth_points & test evaluator

Array BeltLinesDrawNative::gpu_truth_points_from_tbl(const GpuUploadShadow &sh, double req_tick, const PackedFloat32Array &rects) {
	Array out;
	if (!sh.valid || sh.base == INT64_MIN || req_tick < 0.0) {
		return out;
	}
	const float clk_rel = float(req_tick - double(sh.base));
	const int64_t nr = rects.size() / 4;
	for (const auto &kv : sh.kinds) {
		const GpuKindDelta &kd = kv.second;
		if (kd.top <= 0) {
			continue;
		}
		PackedInt32Array pts;
		for (int s = 0; s < kd.top; ++s) {
			const GpuEvalOut ev = gpu_eval_slot_from_shadow(sh, kd.base + s, clk_rel, true);
			if (!ev.valid || ev.hidden || ev.is_copy) {
				continue;
			}
			bool in = nr == 0;
			for (int64_t r = 0; r < nr && !in; ++r) {
				in = ev.x >= rects[r * 4] && ev.z >= rects[r * 4 + 1] && ev.x <= rects[r * 4 + 2] && ev.z <= rects[r * 4 + 3];
			}
			if (in) {
				pts.push_back(int32_t(std::lround(ev.x * 256.0f)));
				pts.push_back(int32_t(std::lround(ev.z * 256.0f)));
			}
		}
		if (!pts.is_empty()) {
			Array e;
			e.push_back(kv.first);
			e.push_back(pts);
			out.push_back(e);
		}
	}
	return out;
}

Array BeltLinesDrawNative::gpu_truth_points_from_shadow_locked(const PackedFloat32Array &rects) const {
	double req_tick = -1.0;
	{
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		req_tick = gpu_presented_meta_.req_tick;
	}
	return gpu_truth_points_from_tbl(gpu_shadow_, req_tick, rects);
}

Array BeltLinesDrawNative::gpu_truth_points_from_presented_snap(const EvalSnap &snap, const GeoSnap *gsnap,
		const std::vector<uint8_t> &drawn_mask, double req_tick, float height, const PackedFloat32Array &rects) const {
	Array out;
	if (req_tick < 0.0) {
		return out;
	}
	const int64_t t0 = int64_t(std::floor(req_tick));
	const int64_t nr = rects.size() / 4;
	std::unordered_map<int64_t, PackedInt32Array> by_kind;
	for (const SnapItem &it : snap.items) {
		Vector3 pos;
		int32_t line = -1;
		double place = 0.0;
		bool hidden = false;
		if (!eval_item_snap(snap, gsnap, height, it, req_tick, pos, line, place, hidden) || hidden ||
				line < 0 || size_t(line) >= drawn_mask.size() || !drawn_mask[size_t(line)]) {
			continue;
		}
		const Entry *e0 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0));
		if (!e0 || e0->blk < 0) {
			continue;
		}
		bool in = nr == 0;
		for (int64_t r = 0; r < nr && !in; ++r) {
			in = pos.x >= rects[r * 4] && pos.z >= rects[r * 4 + 1] && pos.x <= rects[r * 4 + 2] && pos.z <= rects[r * 4 + 3];
		}
		if (in) {
			PackedInt32Array &pts = by_kind[int64_t(e0->kind)];
			pts.push_back(int32_t(std::lround(pos.x * 256.0f)));
			pts.push_back(int32_t(std::lround(pos.z * 256.0f)));
		}
	}
	for (const auto &kv : by_kind) {
		if (!kv.second.is_empty()) {
			Array e;
			e.push_back(kv.first);
			e.push_back(kv.second);
			out.push_back(e);
		}
	}
	return out;
}

Array BeltLinesDrawNative::gpu_truth_points_locked(const PackedFloat32Array &rects) const {
	Array out;
	if (!gpu_has_drawn_ || gpu_base_ == INT64_MIN || gpu_lines_count_ <= 0) {
		return out;
	}
	double eval_tick = gpu_last_drawn_;
	{
		std::lock_guard<std::mutex> plk(gpu_presented_mx_);
		if (gpu_pipe_applied_ && gpu_presented_meta_.req_tick >= 0.0) {
			eval_tick = gpu_presented_meta_.req_tick;
		}
	}
	const float clk_rel = float(eval_tick - double(gpu_base_));
	const int64_t nr = rects.size() / 4;
	for (const auto &kv : gpu_kinds_) {
		const GpuKind &gk = kv.second;
		if (gk.top <= 0) {
			continue;
		}
		PackedInt32Array pts;
		for (int s = 0; s < gk.top; ++s) {
			const GpuSlotOwner &ow = gk.owners[size_t(s)];
			if (ow.rec < 0 || ow.copy != 0) {
				continue;
			}
			const GpuEvalOut ev = gpu_eval_slot(gk.base + s, clk_rel, true);
			if (!ev.valid || ev.hidden || ev.is_copy) {
				continue;
			}
			bool in = nr == 0;
			for (int64_t r = 0; r < nr && !in; ++r) {
				in = ev.x >= rects[r * 4] && ev.z >= rects[r * 4 + 1] && ev.x <= rects[r * 4 + 2] && ev.z <= rects[r * 4 + 3];
			}
			if (in) {
				pts.push_back(int32_t(std::lround(ev.x * 256.0f)));
				pts.push_back(int32_t(std::lround(ev.z * 256.0f)));
			}
		}
		if (!pts.is_empty()) {
			Array e;
			e.push_back(kv.first);
			e.push_back(pts);
			out.push_back(e);
		}
	}
	return out;
}

PackedFloat64Array BeltLinesDrawNative::gpu_eval_items_at(double drawn, const PackedInt64Array &lines) const {
	if (snap_gpu_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		PackedFloat64Array out;
		if (gpu_base_ == INT64_MIN || gpu_lines_count_ <= 0) {
			return out;
		}
		std::vector<uint8_t> want(size_t(gpu_lines_count_), lines.is_empty() ? 1 : 0);
		for (int64_t i = 0; i < lines.size(); ++i) {
			if (lines[i] >= 0 && size_t(lines[i]) < want.size()) {
				want[size_t(lines[i])] = 1;
			}
		}
		for (size_t li = size_t(std::max<int32_t>(gpu_ghost_base_, 0)); li < want.size(); ++li) {
			want[li] = 1; // (--belt-v2-gone-ghost)
		}
		const float clk_rel = float(drawn - double(gpu_base_));
		for (const auto &kv : gpu_kinds_) {
			const GpuKind &gk = kv.second;
			for (int s = 0; s < gk.top; ++s) {
				const GpuSlotOwner &ow = gk.owners[size_t(s)];
				if (ow.rec < 0 || ow.copy != 0 || size_t(ow.rec) >= gpu_rec_st_.size()) {
					continue;
				}
				const GpuEvalOut ev = gpu_eval_slot(gk.base + s, clk_rel, false);
				if (!ev.valid || ev.line < 0 || size_t(ev.line) >= want.size() || !want[size_t(ev.line)]) {
					continue;
				}
				const uint64_t uid = gpu_rec_st_[size_t(ow.rec)].uid_at(int64_t(std::floor(drawn)));
				const double v[7] = { double(int64_t(uid)), double(ev.line), double(ev.place),
					double(ev.x), double(ev.base_y), double(ev.z), ev.hidden ? 0.0 : 1.0 };
				for (double d : v) {
					out.push_back(d);
				}
			}
		}
		return out;
	}
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);
	PackedFloat64Array out;
	if (!eng_ || gpu_base_ == INT64_MIN || gpu_lines_count_ <= 0) {
		return out;
	}
	std::vector<uint8_t> want(size_t(gpu_lines_count_), lines.is_empty() ? 1 : 0);
	for (int64_t i = 0; i < lines.size(); ++i) {
		if (lines[i] >= 0 && size_t(lines[i]) < want.size()) {
			want[size_t(lines[i])] = 1;
		}
	}
	const float clk_rel = float(drawn - double(gpu_base_));
	for (const auto &kv : gpu_kinds_) {
		const GpuKind &gk = kv.second;
		for (int s = 0; s < gk.top; ++s) {
			const GpuSlotOwner &ow = gk.owners[size_t(s)];
			if (ow.rec < 0 || ow.copy != 0) {
				continue;
			}
			const GpuEvalOut ev = gpu_eval_slot(gk.base + s, clk_rel, false);
			if (!ev.valid || ev.line < 0 || size_t(ev.line) >= want.size() || !want[size_t(ev.line)]) {
				continue;
			}
			const ItemRec &r = recs_[size_t(ow.rec)];
			const double v[7] = { double(int64_t(r.uid)), double(ev.line), double(ev.place),
				double(ev.x), double(ev.base_y), double(ev.z), ev.hidden ? 0.0 : 1.0 };
			for (double d : v) {
				out.push_back(d);
			}
		}
	}
	return out;
}

PackedInt64Array BeltLinesDrawNative::gpu_slot_uids() const {
	PackedInt64Array out;
	if (snap_gpu_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		for (const auto &kv : gpu_kinds_) {
			const GpuKind &gk = kv.second;
			for (int s = 0; s < gk.top; ++s) {
				const GpuSlotOwner &ow = gk.owners[size_t(s)];
				if (ow.rec < 0 || ow.copy != 0 || size_t(ow.rec) >= gpu_rec_st_.size()) {
					continue;
				}
				out.push_back(int64_t(gk.base + s));
				out.push_back(int64_t(gpu_rec_st_[size_t(ow.rec)].uid_at(gpu_last_t0_)));
			}
		}
		return out;
	}
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	std::lock_guard<std::mutex> glk(gpu_frame_mx_);
	for (const auto &kv : gpu_kinds_) {
		const GpuKind &gk = kv.second;
		for (int s = 0; s < gk.top; ++s) {
			const GpuSlotOwner &ow = gk.owners[size_t(s)];
			if (ow.rec < 0 || ow.copy != 0 || size_t(ow.rec) >= recs_.size()) {
				continue;
			}
			out.push_back(int64_t(gk.base + s));
			out.push_back(int64_t(recs_[size_t(ow.rec)].uid));
		}
	}
	return out;
}

// ==================================================================
// Lock-free GPU snapshot + exact SmoothState active smoothing
// (--belt-v2-gpu-snap=on, --belt-v2-gpu-smooth=exact)
// ==================================================================

void BeltLinesDrawNative::gpu_snap_reset() {
	gpu_snap_epoch_ = 0;
	gpu_last_snap_gen_ = 0;
	gpu_last_kinds_gen_ = 0;
	gpu_last_lod_thresh_gen_ = 0;
	gpu_struct_key_sent_ = 0;
	gpu_geo_epoch_sent_ = -1;
	gpu_line_dirty_tmp_.clear();
	gpu_last_force_full_ = false;
	gpu_prev_snap_.reset();
	gpu_prev_line_mod_gen_.clear();
	snap_evm_stamp_vec_.clear();
	snap_evm_stamp_ = 0;
	gpu_prev_drawn_ = 0.0;
	gpu_prev_t0_ = INT64_MIN;
	gpu_prev_has_drawn_ = false;
	gpu_prev_drawn_mask_.clear();
	gpu_rec_st_.clear();
	gpu_blk_st_.clear();
	gpu_live_recs_.clear();
	gpu_live_blks_.clear();
	gpu_active_smooth_blks_.clear();
	gpu_active_smooth_recs_.clear();
	gpu_wake_blks_.clear();
	gpu_wake_recs_.clear();
	gpu_cur_pos_stamp_ = 0;
	gpu_prev_pos_stamp_ = 0;
	gpu_cur_rec_stamp_.clear();
	gpu_cur_rec_pos_.clear();
	gpu_prev_rec_stamp_.clear();
	gpu_prev_rec_pos_.clear();
	gpu_blk_changed_stamp_.clear();
	gpu_blk_skipped_stamp_.clear();
	gpu_blk_voted_stamp_.clear();
	gpu_blk_vote_idx_stamp_.clear();
	gpu_blk_vote_idx_.clear();
	gpu_blk_votes_.clear();
	gpu_rec_seen_stamp_.clear();
	gpu_steady_rec_list_.clear();
	gpu_eval_si_list_.clear();
	gpu_eval_tmp_.clear();
	gpu_woken_blks_tmp_.clear();
	gpu_rec_drawn_dirty_stamp_.clear();
	gpu_mv_eval_rec_stamp_.clear();
	gpu_mv_eval_rec_.clear();
	gpu_mv_invalidate_all();
	gpu_prev_line_mod_gen_.clear();
	snap_evm_stamp_vec_.clear();
	snap_evm_stamp_ = 0;
	gpu_mv_prev_height_ = 0.0f;
	gpu_mv_prev_draw_jump_ = -1.0f;
	snap_drawn_key_ok_ = false;
	snap_evl_gen_ = ~0ull;
}

void BeltLinesDrawNative::gpu_snap_add_live_rec(int32_t ri) {
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	if (!st.in_live) {
		st.in_live = true;
		st.live_pos = int32_t(gpu_live_recs_.size());
		gpu_live_recs_.push_back(ri);
	}
}

void BeltLinesDrawNative::gpu_snap_rem_live_rec(int32_t ri) {
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	if (!st.in_live) {
		return;
	}
	const int32_t pos = st.live_pos;
	const int32_t last_ri = gpu_live_recs_.back();
	gpu_live_recs_[size_t(pos)] = last_ri;
	gpu_rec_st_[size_t(last_ri)].live_pos = pos;
	gpu_live_recs_.pop_back();
	st.in_live = false;
	st.live_pos = -1;
}

void BeltLinesDrawNative::gpu_snap_add_live_blk(int32_t bi) {
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	if (!bst.in_live) {
		bst.in_live = true;
		bst.live_pos = int32_t(gpu_live_blks_.size());
		gpu_live_blks_.push_back(bi);
	}
}

void BeltLinesDrawNative::gpu_snap_rem_live_blk(int32_t bi) {
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	if (!bst.in_live) {
		return;
	}
	const int32_t pos = bst.live_pos;
	const int32_t last_bi = gpu_live_blks_.back();
	gpu_live_blks_[size_t(pos)] = last_bi;
	gpu_blk_st_[size_t(last_bi)].live_pos = pos;
	gpu_live_blks_.pop_back();
	bst.in_live = false;
	bst.live_pos = -1;
}

void BeltLinesDrawNative::gpu_snap_add_smooth_blk(int32_t bi) {
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	if (!bst.smooth_active) {
		bst.smooth_active = true;
		bst.smooth_pos = int32_t(gpu_active_smooth_blks_.size());
		gpu_active_smooth_blks_.push_back(bi);
		gpu_mv_mark_blk_bumped(bi);
	}
}

void BeltLinesDrawNative::gpu_snap_rem_smooth_blk(int32_t bi) {
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	if (!bst.smooth_active) {
		return;
	}
	const int32_t pos = bst.smooth_pos;
	const int32_t last_bi = gpu_active_smooth_blks_.back();
	gpu_active_smooth_blks_[size_t(pos)] = last_bi;
	gpu_blk_st_[size_t(last_bi)].smooth_pos = pos;
	gpu_active_smooth_blks_.pop_back();
	bst.smooth_active = false;
	bst.smooth_pos = -1;
	gpu_mv_mark_blk_bumped(bi);
}

void BeltLinesDrawNative::gpu_snap_add_smooth_rec(int32_t ri) {
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	if (!st.smooth_active) {
		st.smooth_active = true;
		st.smooth_pos = int32_t(gpu_active_smooth_recs_.size());
		gpu_active_smooth_recs_.push_back(ri);
	}
}

void BeltLinesDrawNative::gpu_snap_rem_smooth_rec(int32_t ri) {
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	if (!st.smooth_active) {
		return;
	}
	const int32_t pos = st.smooth_pos;
	const int32_t last_ri = gpu_active_smooth_recs_.back();
	gpu_active_smooth_recs_[size_t(pos)] = last_ri;
	gpu_rec_st_[size_t(last_ri)].smooth_pos = pos;
	gpu_active_smooth_recs_.pop_back();
	st.smooth_active = false;
	st.smooth_pos = -1;
}

void BeltLinesDrawNative::gpu_snap_set_blk_wake(int32_t bi, int64_t wt) {
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	bst.kf_wake_t0 = wt;
	if (wt < INT64_MAX && !bst.in_wake) {
		bst.in_wake = true;
		gpu_wake_blks_.push_back(bi);
	}
}

void BeltLinesDrawNative::gpu_snap_set_rec_wake(int32_t ri, int64_t wt) {
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	st.next_wake_t0 = wt;
	if (wt < INT64_MAX && !st.in_wake) {
		st.in_wake = true;
		gpu_wake_recs_.push_back(ri);
	}
}

void BeltLinesDrawNative::gpu_snap_write_blk_const(int32_t slot, int32_t line, float /*t0_f*/, float place) {
	float tmp[beltn::FLOATS] = {};
	tmp[0] = float(line);
	tmp[1] = 1.0f;
	tmp[4] = 0.0f; // constant kt=0 with kv=0: evaluates to `place` for all t and stays bit-identical across ticks (0 bytes uploaded while holding!)
	tmp[5] = place;
	tmp[6] = 0.0f;
	gpu_write_blk_slot(slot, tmp);
}

void BeltLinesDrawNative::gpu_snap_pack_blk_raw(int32_t bi, const EvalSnap &snap, const FrameCfg &cfg, int64_t t0) {
	if (bi < 0 || size_t(bi) >= snap.blocks.size() || size_t(bi) >= gpu_blk_st_.size()) {
		return;
	}
	const SnapBlock &sb = snap.blocks[size_t(bi)];
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	if (bst.gpu_slot < 0 || sb.line < 0 || sb.kf_n == 0) {
		gpu_snap_set_blk_wake(bi, INT64_MAX);
		return;
	}
	const KF *kfs = snap.kfs.data() + sb.kf_off;
	uint32_t act = 0;
	for (uint32_t k = 1; k < sb.kf_n; ++k) {
		if (kfs[k].t <= t0) {
			act = k;
		} else {
			break;
		}
	}
	const uint32_t out_n = std::min<uint32_t>(sb.kf_n - act, uint32_t(GPU_KF));
	float tmp[beltn::FLOATS] = {};
	tmp[0] = float(sb.line);
	tmp[1] = float(out_n);
	for (uint32_t j = 0; j < out_n; ++j) {
		const KF &f = kfs[act + j];
		tmp[4 + j * 3 + 0] = float(f.t - gpu_base_);
		tmp[4 + j * 3 + 1] = float(f.p);
		tmp[4 + j * 3 + 2] = float(f.v);
	}
	gpu_write_blk_slot(bst.gpu_slot, tmp);
	gpu_mv_mark_blk_bumped(bi);

	int64_t wt = INT64_MAX;
	if (act + uint32_t(GPU_KF) < sb.kf_n) {
		wt = std::min(wt, kfs[act + uint32_t(GPU_KF)].t - 1);
	}
	if (cfg.back_hold || cfg.ease_on) {
		const double speed = (sb.line >= 0 && snap.topo && size_t(sb.line) < snap.topo->lines.size())
				? double(snap.topo->lines[size_t(sb.line)].speed)
				: 0.0;
		auto is_jump = [&](int32_t dp) -> bool {
			return (cfg.back_hold && dp > 0 && dp <= 2 * GAP) ||
					(cfg.ease_on && speed > 0.0 && double(-dp) > 2.0 * speed && -dp <= 2 * GAP);
		};
		const int32_t dp0 = place_at_snap(snap, sb, t0 + 1) - place_at_snap(snap, sb, t0);
		if (is_jump(dp0)) {
			wt = std::min(wt, t0);
		}
		if (is_jump(kfs[act].v) && (act + 1 >= sb.kf_n || kfs[act + 1].t > t0 + 1)) {
			wt = std::min(wt, std::max(t0, kfs[act].t));
		}
		for (uint32_t k = act + 1; k < sb.kf_n; ++k) {
			const int64_t tk = kfs[k].t;
			const int32_t dp = place_at_snap(snap, sb, tk) - place_at_snap(snap, sb, tk - 1);
			if (is_jump(dp)) {
				wt = std::min(wt, tk - 1);
			}
			if (is_jump(kfs[k].v) && (k + 1 >= sb.kf_n || kfs[k + 1].t > tk + 1)) {
				wt = std::min(wt, tk);
			}
		}
	}
	gpu_snap_set_blk_wake(bi, wt);
}

int32_t BeltLinesDrawNative::gpu_snap_ensure_blk_slot(int32_t bi, const EvalSnap &snap, const FrameCfg &cfg, int64_t t0) {
	if (bi < 0 || size_t(bi) >= snap.blocks.size() || size_t(bi) >= gpu_blk_st_.size()) {
		return -1;
	}
	const SnapBlock &sb = snap.blocks[size_t(bi)];
	if (sb.line < 0 || sb.kf_n == 0) {
		return -1;
	}
	GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
	if (bst.gpu_slot >= 0 && bst.blk_gen != sb.blk_gen) {
		gpu_deferred_free_blk_slots_.push_back(bst.gpu_slot);
		bst.gpu_slot = -1;
		bst.ref_cnt = 0;
		bst.sm = SmoothState();
		bst.min_smooth_off = INT32_MAX;
		gpu_snap_rem_smooth_blk(bi);
	}
	if (bst.gpu_slot < 0) {
		bst.gpu_slot = gpu_alloc_blk_slot();
		bst.blk_gen = sb.blk_gen;
		bst.mod_seq = sb.mod_seq;
		bst.line = sb.line;
		gpu_snap_add_live_blk(bi);
		gpu_snap_pack_blk_raw(bi, snap, cfg, t0);
	}
	return bst.gpu_slot;
}

void BeltLinesDrawNative::gpu_snap_free_rec_slots(int32_t ri) {
	if (ri < 0 || size_t(ri) >= gpu_rec_st_.size()) {
		return;
	}
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	for (int k = 0; k < HIST; ++k) {
		const int32_t bi = st.ref_blks[k];
		if (bi >= 0 && size_t(bi) < gpu_blk_st_.size()) {
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			if (bst.blk_gen == st.ref_blk_gen[k] && bst.ref_cnt > 0) {
				bst.ref_cnt--;
			}
		}
		st.ref_blks[k] = -1;
		st.ref_blk_gen[k] = 0;
	}
	if (st.synth_slot >= 0) {
		gpu_deferred_free_blk_slots_.push_back(st.synth_slot);
		st.synth_slot = -1;
	}
	if (st.synth_slot2 >= 0) {
		gpu_deferred_free_blk_slots_.push_back(st.synth_slot2);
		st.synth_slot2 = -1;
	}
	if (st.copies > 0 && st.gpu_key != INT64_MIN) {
		auto it = gpu_kinds_.find(st.gpu_key);
		if (it != gpu_kinds_.end()) {
			GpuKind &gk = it->second;
			for (int c = st.copies - 1; c >= 0; --c) {
				if (st.gpu_slots[c] >= 0) {
					gpu_free_slot(gk, st.gpu_slots[c]);
					st.gpu_slots[c] = -1;
				}
			}
		} else {
			for (int c = 0; c < MAX_PILE; ++c) {
				st.gpu_slots[c] = -1;
			}
		}
	}
	st.copies = 0;
	st.gpu_key = INT64_MIN;
}

BeltLinesDrawNative::SmoothState BeltLinesDrawNative::gpu_snap_reconstruct_prev_sm(int32_t ri, uint64_t rec_gen, uint32_t u_stamp) const {
	const GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	if ((st.smooth_active || st.sm_saved_hidden) && st.sm.gen == rec_gen) {
		return st.sm;
	}
	if (!st.smooth_active && st.in_live && st.bound_blk >= 0 && size_t(st.bound_blk) < gpu_blk_st_.size()) {
		const GpuBlkSt &bst = gpu_blk_st_[size_t(st.bound_blk)];
		if (bst.prev_blk_gen == st.bound_blk_gen && bst.was_smooth_stamp == u_stamp) {
			SmoothState sm = bst.prev_sm;
			sm.gen = rec_gen;
			sm.sh_place += double(st.bound_off);
			return sm;
		}
	}
	if (!st.smooth_active && st.in_live && gpu_prev_snap_ && gpu_prev_has_drawn_ &&
			size_t(ri) < gpu_prev_rec_stamp_.size() && gpu_prev_rec_stamp_[size_t(ri)] == gpu_prev_pos_stamp_) {
		const int32_t psi = gpu_prev_rec_pos_[size_t(ri)];
		if (psi >= 0 && size_t(psi) < gpu_prev_snap_->items.size()) {
			const SnapItem &pit = gpu_prev_snap_->items[size_t(psi)];
			if (pit.rec_gen == rec_gen) {
				int32_t pline = -1, pp0 = 0, pp1 = 0;
				double pplace = -1.0;
				const Entry *pe0 = nullptr, *pe1 = nullptr;
				if (eval_item_place_snap(*gpu_prev_snap_, pit, gpu_prev_drawn_, pline, pplace, pe0, pe1, pp0, pp1) &&
						pline >= 0 && size_t(pline) < gpu_prev_drawn_mask_.size() && gpu_prev_drawn_mask_[size_t(pline)]) {
					if (pplace >= 0.0) {
						return { rec_gen, pline, pplace, gpu_prev_drawn_, -1.0, -1.0 };
					}
					return { rec_gen, -1, -1.0, gpu_prev_drawn_, -1.0, -1.0 };
				}
			}
		}
	}
	if (st.sm.gen == rec_gen) {
		return st.sm;
	}
	SmoothState fresh;
	fresh.gen = rec_gen;
	return fresh;
}

void BeltLinesDrawNative::gpu_snap_retire_rec(int32_t ri, uint32_t u_stamp) {
	if (ri < 0 || size_t(ri) >= gpu_rec_st_.size()) {
		return;
	}
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	if (st.in_live && st.rec_gen != 0 && !st.sm_saved_hidden) {
		st.sm = gpu_snap_reconstruct_prev_sm(ri, st.rec_gen, u_stamp);
	}
	st.sm_saved_hidden = false;
	st.wake_is_hide = false;
	gpu_snap_free_rec_slots(ri);
	gpu_snap_rem_smooth_rec(ri);
	gpu_snap_rem_live_rec(ri);
	st.bound_blk = -1;
	st.bound_blk_gen = 0;
	st.bound_off = 0;
	st.gpu_line0 = -1;
	st.mod_seq = 0;
	st.band_deferred = false;
	gpu_snap_set_rec_wake(ri, INT64_MAX);
}

void BeltLinesDrawNative::gpu_snap_compact_kind(GpuKind &gk) {
	if (!gpu_want_compact(gk)) {
		gk.shrink_frames = 0;
		return;
	}
	int dst = 0;
	while (gk.top > gk.used) {
		while (gk.top > 0 && gk.owners[size_t(gk.top - 1)].rec < 0) {
			gk.top--;
		}
		if (gk.top <= gk.used) {
			break;
		}
		while (dst < gk.top && gk.owners[size_t(dst)].rec >= 0) {
			dst++;
		}
		if (dst >= gk.top) {
			break;
		}
		const int src = gk.top - 1;
		const GpuSlotOwner ow = gk.owners[size_t(src)];
		const int abs_src = gk.base + src;
		const int abs_dst = gk.base + dst;
		std::memcpy(&gpu_items_.data[size_t(abs_dst) * beltn::FLOATS],
				&gpu_items_.data[size_t(abs_src) * beltn::FLOATS],
				sizeof(float) * beltn::FLOATS);
		gpu_items_.mark(abs_dst / gpu_items_.per_page);
		gpu_items_.hide(abs_src);
		gk.owners[size_t(dst)] = ow;
		gk.owners[size_t(src)] = { -1, 0 };
		const int32_t src_line = size_t(src) < gk.slot_lines.size() ? gk.slot_lines[size_t(src)] : -1;
		gpu_set_slot_line(gk, src, -1);
		gpu_set_slot_line(gk, dst, src_line);
		if (size_t(dst) < gk.mv_states.size() && size_t(src) < gk.mv_states.size()) {
			gk.mv_states[size_t(dst)] = gk.mv_states[size_t(src)];
			gk.mv_states[size_t(src)] = GpuKind::MvSlotState();
			if (gk.mv_states[size_t(dst)].state == 3 && gk.mv_states[size_t(dst)].moving_pos >= 0 &&
					size_t(gk.mv_states[size_t(dst)].moving_pos) < gk.mv_moving_slots.size()) {
				gk.mv_moving_slots[size_t(gk.mv_states[size_t(dst)].moving_pos)] = dst;
			}
			std::memcpy(&gk.mv_mats[size_t(dst) * 16], &gk.mv_mats[size_t(src) * 16], sizeof(float) * 16);
			std::memcpy(&gk.mv_pos[size_t(dst) * 3], &gk.mv_pos[size_t(src) * 3], sizeof(float) * 3);
		}
		if (size_t(dst) < gk.mv_out_idx.size() && size_t(src) < gk.mv_out_idx.size()) {
			if (gk.mv_out_idx[size_t(dst)] >= 0) {
				gpu_mv_uid_release_slot(gk, dst);
			}
			const int32_t src_oi = gk.mv_out_idx[size_t(src)];
			gk.mv_out_idx[size_t(dst)] = src_oi;
			gk.mv_out_idx[size_t(src)] = -1;
			if (src_oi >= 0 && size_t(src_oi) < gk.mv_oi_to_slot.size() && gk.mv_oi_to_slot[size_t(src_oi)] == src) {
				gk.mv_oi_to_slot[size_t(src_oi)] = dst;
			}
		}
		gk.mv_prev_written_slots.clear();
		gk.mv_full_recheck = true;
		gk.mv_layout_dirty = true;
		gk.top--;
		GpuRecSt &st = gpu_rec_st_[size_t(ow.rec)];
		st.gpu_slots[ow.copy] = dst;
		if (ow.copy == 0) {
			for (int c = 1; c < st.copies; ++c) {
				const int sc = st.gpu_slots[c];
				if (sc >= 0) {
					const int abs_c = gk.base + sc;
					gpu_items_.data[size_t(abs_c) * beltn::FLOATS + 0] = float(dst - sc);
					gpu_items_.mark(abs_c / gpu_items_.per_page);
				}
			}
		} else {
			const int s0 = st.gpu_slots[0];
			gpu_items_.data[size_t(abs_dst) * beltn::FLOATS + 0] = float(s0 - dst);
			gpu_items_.mark(abs_dst / gpu_items_.per_page);
		}
		dst++;
	}
	gk.free_slots.clear();
	gk.meta_dirty = true;
	gk.shrink_frames = 0;
	if (gk.cap > beltn::MIN_RUN && gk.top * 4 <= gk.cap) {
		int new_cap = beltn::MIN_RUN;
		while (new_cap < gk.top * 2) {
			new_cap *= 2;
		}
		if (new_cap < gk.cap) {
			const int new_base = gpu_items_.alloc(new_cap);
			if (gk.top > 0) {
				gpu_items_.copy(gk.base, new_base, gk.top);
			}
			gpu_items_.release(gk.base, gk.cap);
			gk.base = new_base;
			gk.cap = new_cap;
			gk.owners.resize(size_t(new_cap));
			gk.slot_lines.resize(size_t(new_cap), -1);
			gk.mv_states.resize(size_t(new_cap));
			gk.mv_mats.resize(size_t(new_cap) * 16, 0.0f);
			gk.mv_pos.resize(size_t(new_cap) * 3, 0.0f);
			if (gk.mv_uid_active) {
				gk.mv_out_idx.resize(size_t(new_cap), -1);
			} else {
				gk.mv_out_idx.assign(size_t(new_cap), -1);
			}
			gk.mv_full_recheck = true;
			gk.mv_layout_dirty = true;
			gk.meta_dirty = true;
		}
	}
}

int BeltLinesDrawNative::gpu_snap_target_band(const SnapItem &it, const EvalSnap &snap, const GeoSnap *gsnap,
		const FrameCfg &cfg, int64_t t0, int cur_band) const {
	if (!cfg.lod_split) {
		return 0;
	}
	const Entry *e0 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0));
	const int64_t cur_kind = (e0 && e0->blk >= 0) ? e0->kind : it.kind;
	const auto *kmap = cfg.kinds.get();
	bool turns = true;
	if (kmap) {
		auto kit = kmap->find(cur_kind);
		if (kit != kmap->end()) {
			turns = kit->second.turns;
		}
	}
	if (!turns) {
		return 0;
	}
	if (!e0 || e0->blk < 0 || size_t(e0->blk) >= snap.blocks.size()) {
		return cur_band >= 0 ? cur_band : 0;
	}
	const SnapBlock &b0 = snap.blocks[size_t(e0->blk)];
	if (b0.line < 0 || size_t(b0.line) >= snap.lines.size()) {
		return cur_band >= 0 ? cur_band : 0;
	}
	const int32_t p0 = place_at_snap(snap, b0, t0) + e0->off;
	float x = 0.0f, z = 0.0f;
	bool hidden = false;
	point_snap(snap, gsnap, b0.line, double(p0), x, z, hidden);
	const double dist = Vector3(x, cfg.height, z).distance_to(cfg.lod_anchor);
	return beltn::band_for_dist(int64_t(it.uid), dist, cfg.lod_d1, cfg.lod_d2, cfg.lod_jit, cur_band);
}

int BeltLinesDrawNative::gpu_snap_sweep_bands(const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, int64_t t0) {
	const size_t n = gpu_live_recs_.size();
	if (n == 0) {
		if (!cfg.lod_split) {
			gpu_has_nonzero_band_ = false;
			gpu_band_clear_rem_ = 0;
			gpu_band_saw_nonzero_ = false;
		}
		return 0;
	}
	const bool thresh_changed = (cfg.lod_thresh_gen != gpu_last_lod_thresh_gen_);
	const bool anchor_moved = cfg.lod_anchor.distance_squared_to(gpu_lod_anchor_last_) > 16.0;
	if (thresh_changed || anchor_moved) {
		gpu_last_lod_thresh_gen_ = cfg.lod_thresh_gen;
		gpu_lod_anchor_last_ = cfg.lod_anchor;
		gpu_fast_sweep_rem_ = n;
		gpu_band_clear_rem_ = 0;
		gpu_band_saw_nonzero_ = false;
	}
	if (!cfg.lod_split) {
		if (gpu_has_nonzero_band_ && gpu_band_clear_rem_ == 0) {
			gpu_band_clear_rem_ = n;
			gpu_band_saw_nonzero_ = false;
		}
	} else {
		gpu_band_clear_rem_ = 0;
		gpu_band_saw_nonzero_ = false;
	}
	if (!cfg.lod_split && !gpu_has_nonzero_band_ && gpu_fast_sweep_rem_ == 0) {
		return 0;
	}
	size_t budget = gpu_fast_sweep_rem_ > 0 ? BAND_SWEEP_FAST : BAND_SWEEP_NORMAL;
	if (budget > n) {
		budget = n;
	}
	const auto *kmap = cfg.kinds.get();
	int migrated = 0;
	bool saw_nonzero = false;
	size_t scanned = 0;
	for (; scanned < budget; ++scanned) {
		if (gpu_band_cursor_ >= n) {
			gpu_band_cursor_ = 0;
		}
		const int32_t ri = gpu_live_recs_[gpu_band_cursor_++];
		GpuRecSt &st = gpu_rec_st_[size_t(ri)];
		if (!st.in_live || st.gpu_key == INT64_MIN || size_t(ri) >= gpu_prev_rec_stamp_.size() ||
				gpu_prev_rec_stamp_[size_t(ri)] != gpu_prev_pos_stamp_) {
			if (st.in_live && st.band != 0) {
				saw_nonzero = true;
			}
			continue;
		}
		const int32_t si = gpu_prev_rec_pos_[size_t(ri)];
		if (si < 0 || size_t(si) >= snap.items.size()) {
			if (st.band != 0) {
				saw_nonzero = true;
			}
			continue;
		}
		const SnapItem &it = snap.items[size_t(si)];
		const Entry *e0 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0));
		const int64_t cur_kind = (e0 && e0->blk >= 0) ? e0->kind : it.kind;
		if (cur_kind != st.kind) {
			if (st.band != 0) {
				saw_nonzero = true;
			}
			continue;
		}
		const int eval_cur_band = st.band_deferred ? -1 : int(st.band);
		const int want = gpu_snap_target_band(it, snap, gsnap, cfg, t0, eval_cur_band);
		if (want != 0) {
			saw_nonzero = true;
		}
		if (want == int(st.band)) {
			st.band_deferred = false;
			continue;
		}
		KindInfo ki;
		if (kmap) {
			auto kit = kmap->find(cur_kind);
			if (kit != kmap->end()) {
				ki = kit->second;
			}
		}
		const bool vars_all = gpu_vars_all_.load(std::memory_order_acquire);
		const int64_t var = (ki.variants > 1 && (want == 0 || vars_all)) ? beltn::lattice_variant(int64_t(it.uid), 0, ki.variants) : 0;
		const int64_t new_key = cur_kind + var * VARIANT_STEP + int64_t(want) * BAND_STEP;
		if (new_key != st.gpu_key && !gpu_can_use_band_key(new_key, st.gpu_key, int(st.band))) {
			continue;
		}
		if (new_key == st.gpu_key) {
			st.band = int8_t(want);
			st.band_deferred = false;
			if (want != 0) {
				gpu_has_nonzero_band_ = true;
			}
			continue;
		}
		// Migrate slots verbatim into new band's GpuKind (preserving smooth_active, synth_slot, ref_blks!)
		const int64_t old_key = st.gpu_key;
		const int copies = std::min<int>(int(st.copies), MAX_PILE);
		if (copies <= 0) {
			st.band = int8_t(want);
			st.band_deferred = false;
			if (want != 0) {
				gpu_has_nonzero_band_ = true;
			}
			st.gpu_key = new_key;
			continue;
		}
		int32_t old_slots[MAX_PILE];
		int32_t new_slots[MAX_PILE];
		for (int c = 0; c < MAX_PILE; ++c) {
			old_slots[c] = -1;
			new_slots[c] = -1;
		}
		for (int c = 0; c < copies; ++c) {
			old_slots[c] = st.gpu_slots[c];
		}
		if (old_slots[0] < 0) {
			continue;
		}
		st.band = int8_t(want);
		st.band_deferred = false;
		if (want != 0) {
			gpu_has_nonzero_band_ = true;
		}
		GpuKind &new_gk = gpu_kinds_[new_key];
		new_gk.mv_key = new_key;
		for (int c = 0; c < copies; ++c) {
			new_slots[c] = gpu_alloc_slot(new_gk, ri, int8_t(c));
			gpu_mv_mark_slot_dirty(new_gk, new_slots[c]);
		}
		if (new_slots[0] >= 0) {
			gpu_set_slot_line(new_gk, new_slots[0], st.gpu_line0);
		}
		auto old_it = gpu_kinds_.find(old_key);
		if (old_it != gpu_kinds_.end()) {
			GpuKind &old_gk = old_it->second;
			const int old_abs0 = old_gk.base + old_slots[0];
			const int new_abs0 = new_gk.base + new_slots[0];
			const size_t data_n = gpu_items_.data.size();
			if (old_abs0 >= 0 && new_abs0 >= 0 &&
					(size_t(old_abs0) + 1) * beltn::FLOATS <= data_n &&
					(size_t(new_abs0) + 1) * beltn::FLOATS <= data_n) {
				std::memcpy(&gpu_items_.data[size_t(new_abs0) * beltn::FLOATS],
						&gpu_items_.data[size_t(old_abs0) * beltn::FLOATS],
						sizeof(float) * beltn::FLOATS);
				gpu_items_.mark(new_abs0 / gpu_items_.per_page);
			}
			for (int c = 1; c < copies; ++c) {
				if (old_slots[c] < 0 || new_slots[c] < 0) {
					continue;
				}
				const int old_absc = old_gk.base + old_slots[c];
				const int new_absc = new_gk.base + new_slots[c];
				if (old_absc < 0 || new_absc < 0 ||
						(size_t(old_absc) + 1) * beltn::FLOATS > data_n ||
						(size_t(new_absc) + 1) * beltn::FLOATS > data_n) {
					continue;
				}
				float *dstc = &gpu_items_.data[size_t(new_absc) * beltn::FLOATS];
				std::memcpy(dstc, &gpu_items_.data[size_t(old_absc) * beltn::FLOATS], sizeof(float) * beltn::FLOATS);
				dstc[0] = float(new_slots[0] - new_slots[c]);
				gpu_items_.mark(new_absc / gpu_items_.per_page);
			}
			for (int c = copies - 1; c >= 0; --c) {
				if (old_slots[c] >= 0) {
					gpu_free_slot(old_gk, old_slots[c]);
				}
			}
		}
		for (int c = 0; c < copies; ++c) {
			st.gpu_slots[c] = new_slots[c];
		}
		st.gpu_key = new_key;
		migrated++;
	}
	if (gpu_fast_sweep_rem_ > 0) {
		gpu_fast_sweep_rem_ = gpu_fast_sweep_rem_ > scanned ? (gpu_fast_sweep_rem_ - scanned) : 0;
	}
	if (!cfg.lod_split) {
		if (saw_nonzero) {
			gpu_band_saw_nonzero_ = true;
		}
		if (gpu_band_clear_rem_ > 0) {
			gpu_band_clear_rem_ = gpu_band_clear_rem_ > scanned ? (gpu_band_clear_rem_ - scanned) : 0;
			if (gpu_band_clear_rem_ == 0 && !gpu_band_saw_nonzero_) {
				gpu_has_nonzero_band_ = false;
			}
		}
	}
	return migrated;
}

void BeltLinesDrawNative::gpu_snap_rebuild_geo_and_lines(const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg,
		bool need_geo, bool need_lines, bool fastpath, Ref<Image> &out_geo, Ref<Image> &out_lines, bool &bounds_changed) {
	const TopoSnap *topo = snap.topo.get();
	const size_t NL = topo ? topo->lines.size() : snap.lines.size();
	gpu_lines_count_ = int32_t(NL);
	gpu_ghost_base_ = snap.ghost_base();
	const std::vector<Geo> *geos = gsnap ? &gsnap->geo : nullptr;
	if (need_geo) {
		size_t total_pieces = topo ? topo->pieces.size() : 0;
		size_t total_pt_texels = 0;
		for (size_t li = 0; li < NL; ++li) {
			const TopoLine &sl = topo->lines[li];
			for (uint32_t q = 0; q < sl.p_n; ++q) {
				const int32_t pi = topo->pieces[size_t(sl.p_off + q)].piece_id;
				if (geos && pi >= 0 && size_t(pi) < geos->size() && (*geos)[size_t(pi)].has) {
					total_pt_texels += size_t(((*geos)[size_t(pi)].n + 1) / 2);
				}
			}
		}
		gpu_pts_start_ = int32_t(total_pieces);
		const size_t total_texels = std::max<size_t>(1, total_pieces + total_pt_texels);
		const int geo_rows = std::max(1, int((total_texels + GPU_TEX_W - 1) / GPU_TEX_W));
		gpu_geo_buf_.assign(size_t(GPU_TEX_W) * size_t(geo_rows) * 4, 0.0f);
		int32_t prow = 0;
		int32_t pt_texel = gpu_pts_start_;
		for (size_t li = 0; li < NL; ++li) {
			const TopoLine &sl = topo->lines[li];
			for (uint32_t q = 0; q < sl.p_n; ++q) {
				const SnapPiece &sp = topo->pieces[size_t(sl.p_off + q)];
				const int32_t pi = sp.piece_id;
				const Geo *g = (geos && pi >= 0 && size_t(pi) < geos->size() && (*geos)[size_t(pi)].has) ? &(*geos)[size_t(pi)] : nullptr;
				const int n = g ? g->n : 0;
				float *po = &gpu_geo_buf_[size_t(prow) * 4];
				po[0] = float(sp.off);
				po[1] = float(sp.len);
				po[2] = float(pt_texel);
				po[3] = float(n + (g && g->hidden ? 1024 : 0));
				if (g && n > 0) {
					for (int k = 0; k < n; k += 2) {
						float *to = &gpu_geo_buf_[size_t(pt_texel) * 4];
						to[0] = g->x[k];
						to[1] = g->z[k];
						if (k + 1 < n) {
							to[2] = g->x[k + 1];
							to[3] = g->z[k + 1];
						} else {
							to[2] = g->x[k];
							to[3] = g->z[k];
						}
						pt_texel++;
					}
				}
				prow++;
			}
		}
		out_geo = make_table_image(gpu_geo_buf_, geo_rows);
		const bool geo_table_rebuilt = (gpu_geo_gen_sent_ != (gsnap ? gsnap->geo_gen : 0)) ||
				(gpu_geo_epoch_sent_ != snap.geo_epoch()) || !fastpath;
		gpu_geo_gen_sent_ = gsnap ? gsnap->geo_gen : 0;
		gpu_geo_epoch_sent_ = snap.geo_epoch();
		gpu_struct_key_sent_ = snap.struct_key();
		if (geo_table_rebuilt) {
			gpu_mv_dirty_all_ = true;
		}
	}
	if (need_lines) {
		const size_t line_texels = std::max<size_t>(1, NL);
		const int line_rows = std::max(1, int((line_texels + GPU_TEX_W - 1) / GPU_TEX_W));
		const bool can_delta_lines = fastpath && !need_geo &&
				gpu_line_bounds_.size() == NL &&
				gpu_lines_drawn_.size() == NL &&
				gpu_lines_buf_.size() == size_t(GPU_TEX_W) * size_t(line_rows) * 4;
		bool has_b = false;
		float bx0 = 0.0f, bx1 = 0.0f, bz0 = 0.0f, bz1 = 0.0f;
		auto acc_pt = [&](float x0, float x1, float z0, float z1) {
			if (!has_b) {
				bx0 = x0;
				bx1 = x1;
				bz0 = z0;
				bz1 = z1;
				has_b = true;
			} else {
				bx0 = std::min(bx0, x0);
				bx1 = std::max(bx1, x1);
				bz0 = std::min(bz0, z0);
				bz1 = std::max(bz1, z1);
			}
		};
		auto compute_line_bounds = [&](size_t li, const TopoLine &sl) {
			bool any_geo = false;
			LineBounds lb;
			for (uint32_t q = 0; q < sl.p_n; ++q) {
				const int32_t pi = topo->pieces[size_t(sl.p_off + q)].piece_id;
				if (geos && pi >= 0 && size_t(pi) < geos->size() && (*geos)[size_t(pi)].has) {
					const Geo &g = (*geos)[size_t(pi)];
					if (!lb.has) {
						lb.x0 = g.x0;
						lb.x1 = g.x1;
						lb.z0 = g.z0;
						lb.z1 = g.z1;
						lb.has = true;
					} else {
						lb.x0 = std::min(lb.x0, g.x0);
						lb.x1 = std::max(lb.x1, g.x1);
						lb.z0 = std::min(lb.z0, g.z0);
						lb.z1 = std::max(lb.z1, g.z1);
					}
					any_geo = true;
				}
			}
			if (!any_geo) {
				const float fx0 = float(-sl.length) / 256.0f;
				const float fz = float(li);
				lb = { true, fx0, 0.0f, fz, fz };
			}
			gpu_line_bounds_[li] = lb;
		};
		if (can_delta_lines) {
			for (size_t li = 0; li < NL; ++li) {
				const bool dr = li < snap_drawn_.size() && snap_drawn_[li] != 0;
				gpu_lines_buf_[li * 4 + 3] = dr ? float(blend_limit_for(topo->lines[li].speed)) : 0.0f;
				if (dr) {
					if (!gpu_line_bounds_[li].has) {
						compute_line_bounds(li, topo->lines[li]);
					}
					const LineBounds &lb = gpu_line_bounds_[li];
					if (lb.has) {
						acc_pt(lb.x0, lb.x1, lb.z0, lb.z1);
					}
				}
			}
		} else {
			gpu_lines_buf_.assign(size_t(GPU_TEX_W) * size_t(line_rows) * 4, 0.0f);
			gpu_line_bounds_.assign(NL, LineBounds());
			int32_t prow = 0;
			for (size_t li = 0; li < NL; ++li) {
				const TopoLine &sl = topo->lines[li];
				const bool dr = li < snap_drawn_.size() && snap_drawn_[li] != 0;
				float *lo = &gpu_lines_buf_[li * 4];
				lo[0] = float(prow);
				lo[1] = float(sl.p_n);
				lo[2] = float(sl.length);
				lo[3] = dr ? float(blend_limit_for(sl.speed)) : 0.0f;
				if (dr) {
					compute_line_bounds(li, sl);
					const LineBounds &lb = gpu_line_bounds_[li];
					if (lb.has) {
						acc_pt(lb.x0, lb.x1, lb.z0, lb.z1);
					}
				}
				prow += int32_t(sl.p_n);
			}
			if (!fastpath || need_geo) {
				for (auto &kv : gpu_kinds_) {
					kv.second.bounds_dirty = true;
				}
			}
		}
		out_lines = make_table_image(gpu_lines_buf_, line_rows);
		gpu_lines_drawn_ = snap_drawn_;
		gpu_lines_limit_sent_ = blend_limit_for(0);
		if (has_b) {
			const AABB tight(Vector3(bx0, cfg.height - 1.0f, bz0), Vector3(std::max(bx1 - bx0, 0.1f), 4.0f, std::max(bz1 - bz0, 0.1f)));
			const float vol_old = aabb_volume(gpu_bounds_);
			const float vol_new = aabb_volume(tight);
			if (!gpu_bounds_valid_ || !gpu_bounds_.encloses(tight) || vol_old > 16.0f * vol_new + 4096.0f) {
				gpu_bounds_ = tight.grow(16.0f);
				gpu_bounds_valid_ = true;
				bounds_changed = true;
			}
		} else if (!gpu_bounds_valid_) {
			gpu_bounds_ = AABB(Vector3(-16.0f, cfg.height - 1.0f, -16.0f), Vector3(32.0f, 4.0f, 32.0f));
			gpu_bounds_valid_ = true;
			bounds_changed = true;
		}
	}
}

void BeltLinesDrawNative::gpu_snap_commit_rec(const GpuSnapEvalRec &ev, const EvalSnap &snap, const GeoSnap *gsnap,
		const FrameCfg &cfg, int64_t t0, float t0_f) {
	const SnapItem &it = snap.items[size_t(ev.si)];
	const Entry *ih = snap.entries.data() + it.hist_off;
	const size_t nh = size_t(it.hist_n);
	const int32_t ri = ev.ri;
	GpuRecSt &st = gpu_rec_st_[size_t(ri)];
	const Entry &e0_ref = ih[ev.first_e];
	const int64_t cur_kind = e0_ref.kind;
	const int32_t cur_stack = e0_ref.stack;

	KindInfo ki;
	if (cfg.kinds) {
		auto kit = cfg.kinds->find(cur_kind);
		if (kit != cfg.kinds->end()) {
			ki = kit->second;
		}
	}
	if (st.gpu_key == INT64_MIN || st.kind != cur_kind) {
		int b = gpu_snap_target_band(it, snap, gsnap, cfg, t0, -1);
		bool deferred = false;
		if (b != 0 && gpu_frame_ready_active_) {
			const bool vars_all = gpu_vars_all_.load(std::memory_order_acquire);
			const int64_t var_b = (ki.variants > 1 && vars_all) ? beltn::lattice_variant(int64_t(it.uid), 0, ki.variants) : 0;
			const int64_t var_0 = (ki.variants > 1) ? beltn::lattice_variant(int64_t(it.uid), 0, ki.variants) : 0;
			const int64_t tgt_key = cur_kind + var_b * VARIANT_STEP + int64_t(b) * BAND_STEP;
			const int64_t b0_key = cur_kind + var_0 * VARIANT_STEP;
			if (!gpu_can_use_band_key(tgt_key, b0_key, -1)) {
				deferred = true;
				if (b == 2) {
					const int64_t b1_key = cur_kind + var_b * VARIANT_STEP + int64_t(1) * BAND_STEP;
					if (gpu_can_use_band_key(b1_key, b0_key, -1)) {
						b = 1;
					} else {
						b = 0;
					}
				} else {
					b = 0;
				}
			}
		}
		st.band = int8_t(b);
		st.band_deferred = deferred;
		if (b != 0) {
			gpu_has_nonzero_band_ = true;
		}
	} else if (!ki.turns && st.band != 0) {
		st.band = 0;
		st.band_deferred = false;
	}
	const bool vars_all = gpu_vars_all_.load(std::memory_order_acquire);
	const int64_t var = (ki.variants > 1 && (st.band == 0 || vars_all)) ? beltn::lattice_variant(int64_t(it.uid), 0, ki.variants) : 0;
	const int64_t want_key = cur_kind + var * VARIANT_STEP + int64_t(st.band) * BAND_STEP;
	const int copies = std::max(1, std::min(cur_stack, MAX_PILE));
	const bool was_smooth = st.smooth_active;
	const bool key_changed = (st.gpu_key != want_key);

	if (st.gpu_key != want_key && st.gpu_key != INT64_MIN) {
		auto old_it = gpu_kinds_.find(st.gpu_key);
		if (old_it != gpu_kinds_.end()) {
			GpuKind &old_gk = old_it->second;
			for (int c = st.copies - 1; c >= 0; --c) {
				if (st.gpu_slots[c] >= 0) {
					gpu_free_slot(old_gk, st.gpu_slots[c]);
					st.gpu_slots[c] = -1;
				}
			}
		} else {
			for (int c = 0; c < MAX_PILE; ++c) {
				st.gpu_slots[c] = -1;
			}
		}
		st.copies = 0;
		st.gpu_key = INT64_MIN;
	}
	GpuKind &gk = gpu_kinds_[want_key];
	gk.mv_key = want_key;
	if (st.copies > copies) {
		for (int c = st.copies - 1; c >= copies; --c) {
			if (st.gpu_slots[c] >= 0) {
				gpu_free_slot(gk, st.gpu_slots[c]);
				st.gpu_slots[c] = -1;
			}
		}
		st.copies = int8_t(copies);
	} else if (st.copies < copies) {
		for (int c = st.copies; c < copies; ++c) {
			st.gpu_slots[c] = gpu_alloc_slot(gk, ri, int8_t(c));
		}
		st.copies = int8_t(copies);
	}
	st.gpu_key = want_key;
	st.gpu_line0 = ev.cur_line;
	gk.bounds_dirty = true;
	st.sm_saved_hidden = false;
	st.wake_is_hide = false;

	const bool b0_smooth = (ev.cur_b0 >= 0 && size_t(ev.cur_b0) < gpu_blk_st_.size() && gpu_blk_st_[size_t(ev.cur_b0)].smooth_active);
	const bool b1_smooth = (!ev.e0_eq_e1 && ev.cur_b1 >= 0 && size_t(ev.cur_b1) < gpu_blk_st_.size() && gpu_blk_st_[size_t(ev.cur_b1)].smooth_active);
	const bool self_smooth = ev.moved || ev.new_sm.sh_hold >= 0.0 || ev.new_sm.sh_lag >= 0.0;
	bool matches_blk_smooth = false;
	if (b0_smooth && self_smooth && ev.e0_eq_e1 && ev.cur_place >= 0.0 && ev.p1 >= 0) {
		GpuBlkSt &bst = gpu_blk_st_[size_t(ev.cur_b0)];
		if (std::fabs((ev.sm_place - double(ev.cur_off)) - bst.sm.sh_place) < 1e-4 &&
				ev.new_sm.sh_hold == bst.sm.sh_hold &&
				ev.new_sm.sh_lag == bst.sm.sh_lag &&
				ev.new_sm.sh_drawn == bst.sm.sh_drawn) {
			matches_blk_smooth = true;
			if (ev.cur_off < bst.min_smooth_off) {
				bst.min_smooth_off = ev.cur_off;
			}
		}
	}

	const bool need_synth = (self_smooth && !matches_blk_smooth) || (!self_smooth && (b0_smooth || b1_smooth || ev.mat_blend));
	int64_t mat_change_from = INT64_MAX;
	for (size_t k = ev.first_e + 1; k < nh; ++k) {
		const Entry &ek = ih[k];
		if (ek.blk >= 0 && (ek.kind != cur_kind || ek.stack != cur_stack)) {
			mat_change_from = ek.from;
			break;
		}
	}
	int32_t new_ref_blks[HIST] = { -1, -1, -1, -1 };
	uint64_t new_ref_gen[HIST] = { 0, 0, 0, 0 };
	int out_entries = 0;
	float tmp[beltn::FLOATS] = {};

	if (need_synth) {
		bool mat_hide_emitted = false;
		int64_t ghost_hold_wt = INT64_MAX;
		if (self_smooth && ev.cur_place >= 0.0) {
			if (st.synth_slot < 0) {
				st.synth_slot = gpu_alloc_blk_slot();
			}
			if (st.synth_slot2 >= 0) {
				gpu_deferred_free_blk_slots_.push_back(st.synth_slot2);
				st.synth_slot2 = -1;
			}
			gpu_snap_write_blk_const(st.synth_slot, ev.cur_line, t0_f, float(ev.sm_place));
			tmp[0] = -1.0e6f; // constant from0: stays bit-identical across ticks while synth_slot holds (0 dirty item pages!)
			tmp[1] = float(st.synth_slot);
			tmp[2] = 0.0f;
			out_entries = 1;
		} else if (ev.same_line_blend) {
			// Un-smoothed item on a smoothed block (or transitioning onto/from a smoothed block, same line <= 2*GAP, including p < 0!)
			if (st.synth_slot < 0) {
				st.synth_slot = gpu_alloc_blk_slot();
			}
			if (st.synth_slot2 >= 0) {
				gpu_deferred_free_blk_slots_.push_back(st.synth_slot2);
				st.synth_slot2 = -1;
			}
			float btmp[beltn::FLOATS] = {};
			btmp[0] = float(ev.cur_line);
			btmp[1] = 1.0f;
			btmp[4] = (ev.p1 == ev.p0) ? 0.0f : t0_f;
			btmp[5] = float(ev.p0);
			btmp[6] = float(ev.p1 - ev.p0);
			gpu_write_blk_slot(st.synth_slot, btmp);
			tmp[0] = -1.0e6f;
			tmp[1] = float(st.synth_slot);
			tmp[2] = 0.0f;
			out_entries = 1;
		} else {
			// Cross-line handover or >2*GAP jump while b0 and/or b1 is smoothed: raw p0 at t0_f + raw p1 at t0_f + 1
			if (b0_smooth) {
				if (st.synth_slot < 0) {
					st.synth_slot = gpu_alloc_blk_slot();
				}
				gpu_snap_write_blk_const(st.synth_slot, ev.cur_line, t0_f, float(ev.p0));
				tmp[0] = -1.0e6f;
				tmp[1] = float(st.synth_slot);
				tmp[2] = 0.0f;
				out_entries = 1;
			} else {
				const int32_t gslot0 = gpu_snap_ensure_blk_slot(ev.cur_b0, snap, cfg, t0);
				if (gslot0 >= 0) {
					new_ref_blks[0] = ev.cur_b0;
					new_ref_gen[0] = snap.blocks[size_t(ev.cur_b0)].blk_gen;
					tmp[0] = float(ih[ev.first_e].from - gpu_base_);
					tmp[1] = float(gslot0);
					tmp[2] = float(ev.cur_off);
					out_entries = 1;
				}
			}
			bool used_synth2 = false;
			if (ev.first_e + 1 < nh && ih[ev.first_e + 1].from == t0 + 1 && ih[ev.first_e + 1].blk >= 0) {
				const Entry &ek = ih[ev.first_e + 1];
				const int32_t nl_g = (size_t(ek.blk) < snap.blocks.size()) ? snap.blocks[size_t(ek.blk)].line : -1;
				const bool ghost_edge = nl_g >= 0 && nl_g != ev.cur_line &&
						(ev.cur_line >= snap.ghost_base() || nl_g >= snap.ghost_base()) &&
						draw_jump_hold_.load(std::memory_order_relaxed);
				if (ghost_edge) {
					ghost_hold_wt = t0 + 1;
				} else if (ek.kind != cur_kind || ek.stack != cur_stack) {
					tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
					tmp[out_entries * 3 + 1] = -1.0f;
					tmp[out_entries * 3 + 2] = 0.0f;
					out_entries++;
					mat_hide_emitted = true;
				} else {
					const bool ek_smooth = size_t(ek.blk) < gpu_blk_st_.size() && gpu_blk_st_[size_t(ek.blk)].smooth_active;
					if (ek_smooth && size_t(ek.blk) < snap.blocks.size() && snap.blocks[size_t(ek.blk)].line >= 0) {
						int32_t s1 = -1;
						if (b0_smooth) {
							if (st.synth_slot2 < 0) {
								st.synth_slot2 = gpu_alloc_blk_slot();
							}
							s1 = st.synth_slot2;
							used_synth2 = true;
						} else {
							if (st.synth_slot < 0) {
								st.synth_slot = gpu_alloc_blk_slot();
							}
							s1 = st.synth_slot;
						}
						gpu_snap_write_blk_const(s1, snap.blocks[size_t(ek.blk)].line, t0_f + 1.0f, float(ev.p1));
						tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
						tmp[out_entries * 3 + 1] = float(s1);
						tmp[out_entries * 3 + 2] = 0.0f;
						out_entries++;
					} else {
						const int32_t gslot = gpu_snap_ensure_blk_slot(ek.blk, snap, cfg, t0);
						if (gslot >= 0) {
							new_ref_blks[out_entries] = ek.blk;
							new_ref_gen[out_entries] = snap.blocks[size_t(ek.blk)].blk_gen;
							tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
							tmp[out_entries * 3 + 1] = float(gslot);
							tmp[out_entries * 3 + 2] = float(ek.off);
							out_entries++;
						}
					}
				}
			}
			if (!used_synth2 && st.synth_slot2 >= 0) {
				gpu_deferred_free_blk_slots_.push_back(st.synth_slot2);
				st.synth_slot2 = -1;
			}
		}
		if (!mat_hide_emitted && mat_change_from < INT64_MAX && out_entries < HIST) {
			const int64_t hide_from = (ev.mat_blend && !self_smooth && mat_change_from == t0 + 1) ? (mat_change_from + 1) : mat_change_from;
			tmp[out_entries * 3 + 0] = float(hide_from - gpu_base_);
			tmp[out_entries * 3 + 1] = -1.0f;
			tmp[out_entries * 3 + 2] = 0.0f;
			out_entries++;
			mat_hide_emitted = (hide_from == mat_change_from);
		}
		st.sm = ev.new_sm;
		st.bound_blk = -1;
		st.bound_blk_gen = 0;
		st.bound_off = 0;
		gpu_snap_add_smooth_rec(ri);
		int64_t wt = INT64_MAX;
		if (ghost_hold_wt < wt) {
			wt = ghost_hold_wt;
		}
		if (ev.first_e + 1 < nh) {
			wt = std::min(wt, ih[ev.first_e + 1].from);
		}
		if (mat_change_from < INT64_MAX) {
			const int64_t mat_wt = (ev.mat_blend && !self_smooth && mat_change_from == t0 + 1)
					? mat_change_from
					: (mat_hide_emitted ? mat_change_from : (mat_change_from - 1));
			wt = std::min(wt, mat_wt);
		}
		gpu_snap_set_rec_wake(ri, wt);
	} else {
		if (st.synth_slot >= 0) {
			gpu_deferred_free_blk_slots_.push_back(st.synth_slot);
			st.synth_slot = -1;
		}
		if (st.synth_slot2 >= 0) {
			gpu_deferred_free_blk_slots_.push_back(st.synth_slot2);
			st.synth_slot2 = -1;
		}
		gpu_snap_rem_smooth_rec(ri);
		// Preserve existing gpu_items_ entry window when preceding entries (< ev.first_e) still reference
		// the same live non-smoothed blocks, match cur_kind/cur_stack, and all entries fit in HIST.
		size_t pack_start = ev.first_e;
		if (pack_start > 0 && nh <= HIST && st.in_live && !was_smooth && !key_changed && st.gpu_slots[0] >= 0) {
			const int abs0_cur = gk.base + st.gpu_slots[0];
			const float *cur_p = &gpu_items_.data[size_t(abs0_cur) * beltn::FLOATS];
			bool can_keep = (cur_p[0] == float(ih[0].from - gpu_base_));
			for (size_t k = 0; k < pack_start && can_keep; ++k) {
				const Entry &ek = ih[k];
				if (ek.blk >= 0 && (ek.kind != cur_kind || ek.stack != cur_stack)) {
					can_keep = false;
					break;
				}
				const int32_t kb = ek.blk;
				if (kb >= 0) {
					if (size_t(kb) >= snap.blocks.size() || size_t(kb) >= gpu_blk_st_.size()) {
						can_keep = false;
					} else {
						const GpuBlkSt &kbst = gpu_blk_st_[size_t(kb)];
						const SnapBlock &ksb = snap.blocks[size_t(kb)];
						if (kbst.gpu_slot < 0 || kbst.blk_gen != ksb.blk_gen || kbst.smooth_active ||
								st.ref_blks[k] != kb || st.ref_blk_gen[k] != ksb.blk_gen) {
							can_keep = false;
						}
					}
				}
			}
			if (can_keep) {
				pack_start = 0;
			}
		}
		bool mat_change_hit = false;
		bool mat_hide_emitted = false;
		int64_t mat_hit_from = INT64_MAX;
		int64_t ghost_hold_wt = INT64_MAX;
		size_t packed_end = pack_start;
		for (size_t k = pack_start; k < nh && out_entries < HIST; ++k) {
			const Entry &ek = ih[k];
			if (k > ev.first_e && ek.blk >= 0 && ih[k - 1].blk >= 0 &&
					size_t(ek.blk) < snap.blocks.size() && size_t(ih[k - 1].blk) < snap.blocks.size()) {
				const int32_t pl = snap.blocks[size_t(ih[k - 1].blk)].line;
				const int32_t nl = snap.blocks[size_t(ek.blk)].line;
				if (pl >= 0 && nl >= 0 && pl != nl && (pl >= snap.ghost_base() || nl >= snap.ghost_base()) &&
						draw_jump_hold_.load(std::memory_order_relaxed)) {
					ghost_hold_wt = (ek.from == t0 + 1) ? ek.from : (ek.from - 1);
					break;
				}
			}
			if (k > ev.first_e && ek.blk >= 0 && (ek.kind != cur_kind || ek.stack != cur_stack)) {
				mat_change_hit = true;
				mat_hit_from = ek.from;
				tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
				tmp[out_entries * 3 + 1] = -1.0f;
				tmp[out_entries * 3 + 2] = 0.0f;
				out_entries++;
				mat_hide_emitted = true;
				break;
			}
			int32_t gslot = -1;
			if (ek.blk >= 0) {
				gslot = gpu_snap_ensure_blk_slot(ek.blk, snap, cfg, t0);
				if (gslot >= 0) {
					new_ref_blks[out_entries] = ek.blk;
					new_ref_gen[out_entries] = snap.blocks[size_t(ek.blk)].blk_gen;
				}
			}
			tmp[out_entries * 3 + 0] = float(ek.from - gpu_base_);
			tmp[out_entries * 3 + 1] = float(gslot);
			tmp[out_entries * 3 + 2] = float(ek.off);
			out_entries++;
			packed_end = k + 1;
		}
		if (!mat_change_hit && packed_end < nh) {
			const Entry &enext = ih[packed_end];
			if (enext.blk >= 0 && (enext.kind != cur_kind || enext.stack != cur_stack)) {
				mat_change_hit = true;
				mat_hit_from = enext.from;
			}
		}
		st.bound_blk = ev.cur_b0;
		st.bound_blk_gen = (ev.cur_b0 >= 0 && size_t(ev.cur_b0) < snap.blocks.size()) ? snap.blocks[size_t(ev.cur_b0)].blk_gen : 0;
		st.bound_off = ev.cur_off;
		// Schedule a rec wakeup ONLY when the GPU shader cannot run the future hist transition natively:
		// (a) 5th entry needs window slide, (b) current or target block is smooth_active, (c) same-line jump triggers hold/ease,
		// (d) hide/off-view entry (ek.blk < 0 or !drawn) at ek.from so we snapshot st.sm with 0 VRAM writes before next capture,
		// or (e) future material/stack change at mat_hit_from so we migrate cleanly into the new GpuKind.
		int64_t wt = INT64_MAX;
		int64_t hide_wt = INT64_MAX;
		if (ghost_hold_wt < wt) {
			wt = ghost_hold_wt;
		} else if (mat_change_hit) {
			wt = std::min(wt, mat_hide_emitted ? mat_hit_from : (mat_hit_from - 1));
		} else if (packed_end < nh) {
			wt = std::min(wt, ih[packed_end].from - 1);
		}
		const size_t scan_end = (mat_change_hit && packed_end < nh) ? (packed_end + 1) : packed_end;
		for (size_t k = ev.first_e + 1; k < scan_end; ++k) {
			const Entry &ek = ih[k];
			const bool is_mat_edge = (k >= packed_end);
			const bool leave_smooth = b0_smooth && k == ev.first_e + 1;
			const bool enter_smooth = ek.blk >= 0 && size_t(ek.blk) < gpu_blk_st_.size() && gpu_blk_st_[size_t(ek.blk)].smooth_active;
			if (leave_smooth || enter_smooth) {
				wt = std::min(wt, ek.from - 1);
			}
			if (!is_mat_edge) {
				if (ek.blk < 0) {
					hide_wt = std::min(hide_wt, ek.from);
					continue;
				}
				if (size_t(ek.blk) < snap.blocks.size()) {
					const int32_t nl = snap.blocks[size_t(ek.blk)].line;
					if (nl < 0 || size_t(nl) >= snap_drawn_.size() || !snap_drawn_[size_t(nl)]) {
						hide_wt = std::min(hide_wt, ek.from);
						continue;
					}
				}
			}
			if (leave_smooth || enter_smooth) {
				continue;
			}
			const Entry &ep = ih[k - 1];
			if ((cfg.back_hold || cfg.ease_on) && ep.blk >= 0 && ek.blk >= 0 &&
					size_t(ep.blk) < snap.blocks.size() && size_t(ek.blk) < snap.blocks.size()) {
				const SnapBlock &bp = snap.blocks[size_t(ep.blk)];
				const SnapBlock &bn = snap.blocks[size_t(ek.blk)];
				if (bp.line >= 0 && bp.line == bn.line && snap.topo && size_t(bp.line) < snap.topo->lines.size()) {
					const int32_t dp = (place_at_snap(snap, bn, ek.from) + ek.off) -
							(place_at_snap(snap, bp, ek.from - 1) + ep.off);
					const double speed = double(snap.topo->lines[size_t(bp.line)].speed);
					const bool trig_back = cfg.back_hold && dp > 0 && dp <= 2 * GAP;
					const bool trig_ease = cfg.ease_on && speed > 0.0 && double(-dp) > 2.0 * speed && -dp <= 2 * GAP;
					if (trig_back || trig_ease) {
						wt = std::min(wt, ek.from - 1);
					}
				}
			}
		}
		if (hide_wt < wt) {
			wt = hide_wt;
			st.wake_is_hide = true;
		} else {
			st.wake_is_hide = false;
		}
		gpu_snap_set_rec_wake(ri, wt);
	}

	// Update block refcounts (increment new first, then decrement old)
	for (int k = 0; k < HIST; ++k) {
		if (new_ref_blks[k] >= 0 && size_t(new_ref_blks[k]) < gpu_blk_st_.size()) {
			gpu_blk_st_[size_t(new_ref_blks[k])].ref_cnt++;
		}
	}
	for (int k = 0; k < HIST; ++k) {
		const int32_t old_bi = st.ref_blks[k];
		if (old_bi >= 0 && size_t(old_bi) < gpu_blk_st_.size()) {
			GpuBlkSt &ob = gpu_blk_st_[size_t(old_bi)];
			if (ob.blk_gen == st.ref_blk_gen[k] && ob.ref_cnt > 0) {
				ob.ref_cnt--;
			}
		}
		st.ref_blks[k] = new_ref_blks[k];
		st.ref_blk_gen[k] = new_ref_gen[k];
	}

	st.rec_gen = it.rec_gen;
	st.mod_seq = it.mod_seq;
	st.uid = it.uid;
	st.prev_uid = it.prev_uid;
	st.uid_from = it.uid_from;
	st.kind = cur_kind;
	st.stack = cur_stack;
	gpu_snap_add_live_rec(ri);

	const float yaw_unit = float(double(beltn::posmod(int64_t(beltn::hash_int(int64_t(it.uid))), 2001)) / 1000.0 - 1.0);
	tmp[12] = float(out_entries);
	tmp[13] = float(int64_t(it.uid) & 0xFFFFF);
	tmp[14] = ki.lift;
	tmp[15] = yaw_unit;

	const int s0 = st.gpu_slots[0];
	gpu_set_slot_line(gk, s0, st.gpu_line0);
	const int abs0 = gk.base + s0;
	float *o = &gpu_items_.data[size_t(abs0) * beltn::FLOATS];
	if (std::memcmp(tmp, o, sizeof(tmp)) != 0) {
		std::memcpy(o, tmp, sizeof(tmp));
		gpu_items_.mark(abs0 / gpu_items_.per_page);
	}
	for (int c = 1; c < copies; ++c) {
		const int sc = st.gpu_slots[c];
		const int absc = gk.base + sc;
		float tmpc[beltn::FLOATS] = {};
		tmpc[0] = float(s0 - sc);
		tmpc[1] = float(c);
		tmpc[2] = ki.pile;
		tmpc[12] = 16.0f;
		float *oc = &gpu_items_.data[size_t(absc) * beltn::FLOATS];
		if (std::memcmp(tmpc, oc, sizeof(tmpc)) != 0) {
			std::memcpy(oc, tmpc, sizeof(tmpc));
			gpu_items_.mark(absc / gpu_items_.per_page);
		}
	}
	for (int c = 0; c < copies; ++c) {
		const int sc = st.gpu_slots[c];
		if (sc >= 0) {
			gpu_mv_mark_slot_dirty(gk, sc);
		}
	}
}

bool BeltLinesDrawNative::gpu_frame_snap_core(const PackedInt64Array &lines, double drawn, bool mv_on, int mv_max_band,
		const Vector3 &req_square, const FrameCfg *job_cfg, GpuStagedFrame &out) {
	out = GpuStagedFrame();
	const bool use_job_cfg = gpu_job_cfg_.load(std::memory_order_acquire);
	if (!tls_in_gpu_worker) {
		tables_wait();
		// Non-blocking drain of pending attach & geometry setters in static scenes / unit tests (never waits on worker!).
		if (pend_attach_has_.load(std::memory_order_acquire)) {
			const bool cur_busy = engine_.is_valid() && engine_->busy();
			bool tgt_busy = false;
			{
				std::lock_guard<std::mutex> al(pend_attach_mx_);
				tgt_busy = pend_attach_eng_.is_valid() && pend_attach_eng_->busy();
			}
			if (!cur_busy && !tgt_busy) {
				std::unique_lock<std::mutex> tl(tables_mx_, std::try_to_lock);
				if (tl.owns_lock()) {
					finish_pending_attach_locked();
					apply_pending_locked();
					refresh_geo();
				}
			}
		}
		if (pend_n_.load(std::memory_order_acquire) > 0 || geo_dirty_.load(std::memory_order_acquire) ||
				geo_keys_pend_.load(std::memory_order_acquire)) {
			std::unique_lock<std::mutex> tl(tables_mx_, std::try_to_lock);
			if (tl.owns_lock()) {
				apply_pending_locked();
				refresh_geo();
			}
		}
	}
	std::shared_ptr<const EvalSnap> snap;
	std::shared_ptr<const GeoSnap> gsnap;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		snap = published_snap_;
		gsnap = published_geo_;
	}
	if (!snap) {
		out.valid = true;
		out.skipped = false;
		out.empty = true;
		std::lock_guard<std::mutex> gpu_lk(gpu_frame_mx_);
		out.force_clear = gpu_force_clear_pending_;
		gpu_force_clear_pending_ = false;
		return true;
	}
	FrameCfg cfg;
	if (use_job_cfg && job_cfg != nullptr) {
		cfg = *job_cfg;
	} else {
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			cfg = view_cfg_;
		}
		cfg.seam_hold_on = seam_hold_.load(std::memory_order_acquire);
		if (use_job_cfg && cfg.draw_sq_on && req_square.z >= 0.0f) {
			cfg.draw_sq[0] = req_square.x;
			cfg.draw_sq[1] = req_square.y;
			cfg.draw_sq[2] = req_square.z;
		}
	}
	std::lock_guard<std::mutex> gpu_lk(gpu_frame_mx_);
	const uint64_t my_live_seq = gpu_live_seq_.fetch_add(1, std::memory_order_acq_rel) + 1;
	if (use_job_cfg && cfg.view_clear_gen != snap_view_clear_gen_) {
		snap_view_q_valid_ = false;
		snap_view_clear_gen_ = cfg.view_clear_gen;
	}
	struct SnapGuard {
		BeltLinesDrawNative *self;
		SnapGuard(BeltLinesDrawNative *s, const EvalSnap *sp, double dr) : self(s) {
			self->gpu_active_snap_ = sp;
			self->gpu_active_drawn_ = dr;
		}
		~SnapGuard() {
			self->gpu_active_snap_ = nullptr;
			self->gpu_active_drawn_ = 0.0;
		}
	} snap_ctx_guard(this, snap.get(), drawn);
	gpu_snapshot_ready_keys();
	const int64_t t_start = beltn::now_us();
	gpu_height_ = cfg.height;

	// Epoch change (rebuild / attach / clear): reset frame-owned GPU tables cleanly
	if (gpu_snap_epoch_ != snap->epoch) {
		gpu_reset();
		gpu_snap_reset();
		gpu_snap_epoch_ = snap->epoch;
	}
	drain_requeue_locked();
	if (int32_t(gpu_rec_st_.size()) < snap->max_rec_idx) {
		gpu_rec_st_.resize(size_t(snap->max_rec_idx));
	}
	if (gpu_blk_st_.size() < snap->blocks.size()) {
		gpu_blk_st_.resize(snap->blocks.size());
	}

	// Step 1: Compute snap_drawn_ mask (identical to CPU frame_snap())
	const int64_t ggen = gsnap ? gsnap->geo_gen : 0;
	int64_t culled_delta = 0;
	const bool drawn_new = update_snap_drawn(*snap, gsnap.get(), cfg, lines, ggen, culled_delta);

	const int64_t t0 = int64_t(std::floor(drawn));
	const double frac = drawn - double(t0);
	frame_t0_.store(t0, std::memory_order_release);
	gpu_last_t0_ = t0;
	gpu_last_drawn_ = drawn;
	gpu_has_drawn_ = true;

	bool rebased = false;
	if (gpu_base_ == INT64_MIN || t0 - gpu_base_ > REBASE_SPAN || gpu_base_ - t0 > REBASE_SPAN) {
		gpu_base_ = t0 - 64;
		rebased = true;
	}
	const float clk_rel = float(drawn - double(gpu_base_));
	const float t0_f = std::floor(clk_rel);

	const bool fastpath = gpu_fastpath_.load(std::memory_order_acquire);
	const bool drawn_changed = (snap_drawn_ != gpu_lines_drawn_);
	const bool snap_changed = (snap->gen != gpu_last_snap_gen_);
	const bool kinds_changed = (cfg.kinds_gen != gpu_last_kinds_gen_);
	const bool struct_changed = !gpu_prev_snap_ || gpu_prev_snap_->struct_key() != snap->struct_key() ||
			gpu_prev_drawn_mask_.size() != snap_drawn_.size();
	const bool force_full = rebased || kinds_changed || !gpu_prev_snap_ || (!fastpath && drawn_changed);
	gpu_last_force_full_ = force_full;
	if (force_full) {
		st_snap_force_full_++;
	}

	// Scan block & rec wakeup lists (compacting inactive entries)
	gpu_woken_blks_tmp_.clear();
	{
		size_t w = 0;
		for (size_t i = 0; i < gpu_wake_blks_.size(); ++i) {
			const int32_t bi = gpu_wake_blks_[i];
			if (bi < 0 || size_t(bi) >= gpu_blk_st_.size()) {
				continue;
			}
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			if (!bst.in_live || bst.smooth_active || bst.kf_wake_t0 == INT64_MAX) {
				bst.in_wake = false;
				bst.kf_wake_t0 = INT64_MAX;
				continue;
			}
			if (bst.kf_wake_t0 <= t0) {
				gpu_woken_blks_tmp_.push_back(bi);
			}
			gpu_wake_blks_[w++] = bi;
		}
		gpu_wake_blks_.resize(w);
	}
	for (int32_t bi : gpu_active_smooth_blks_) {
		const GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
		if (bst.min_smooth_off < INT32_MAX && size_t(bi) < snap->blocks.size()) {
			const SnapBlock &sb = snap->blocks[size_t(bi)];
			if (sb.line >= 0 && sb.blk_gen == bst.blk_gen &&
					place_at_snap(*snap, sb, t0 + 1) + bst.min_smooth_off < 0) {
				gpu_woken_blks_tmp_.push_back(bi);
			}
		}
	}
	size_t woken_recs_n = 0;
	size_t woken_recs_vote = 0;
	{
		size_t w = 0;
		for (size_t i = 0; i < gpu_wake_recs_.size(); ++i) {
			const int32_t ri = gpu_wake_recs_[i];
			if (ri < 0 || size_t(ri) >= gpu_rec_st_.size()) {
				continue;
			}
			GpuRecSt &st = gpu_rec_st_[size_t(ri)];
			if (st.next_wake_t0 == INT64_MAX) {
				st.in_wake = false;
				continue;
			}
			if (st.next_wake_t0 <= t0) {
				woken_recs_n++;
				if (!st.wake_is_hide) {
					woken_recs_vote++;
				}
			}
			gpu_wake_recs_[w++] = ri;
		}
		gpu_wake_recs_.resize(w);
	}
	const bool want_multi_rec_vote = (woken_recs_vote >= 2 && t0 != gpu_prev_t0_);
	const bool need_update = snap_changed || force_full || drawn_changed || !gpu_woken_blks_tmp_.empty() || want_multi_rec_vote || (t0 < gpu_prev_t0_);

	// Bump stamp for this frame
	gpu_snap_stamp_++;
	if (gpu_snap_stamp_ == 0) {
		gpu_snap_stamp_ = 1;
		std::fill(gpu_blk_changed_stamp_.begin(), gpu_blk_changed_stamp_.end(), 0u);
		std::fill(gpu_blk_skipped_stamp_.begin(), gpu_blk_skipped_stamp_.end(), 0u);
		std::fill(gpu_blk_voted_stamp_.begin(), gpu_blk_voted_stamp_.end(), 0u);
		std::fill(gpu_blk_vote_idx_stamp_.begin(), gpu_blk_vote_idx_stamp_.end(), 0u);
		std::fill(gpu_rec_seen_stamp_.begin(), gpu_rec_seen_stamp_.end(), 0u);
		std::fill(gpu_rec_drawn_dirty_stamp_.begin(), gpu_rec_drawn_dirty_stamp_.end(), 0u);
		for (GpuBlkSt &b : gpu_blk_st_) {
			b.was_smooth_stamp = 0;
		}
	}
	const uint32_t u_stamp = gpu_snap_stamp_;

	// Save prev_sm for every currently active smooth block before mutating anything
	for (int32_t bi : gpu_active_smooth_blks_) {
		GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
		bst.prev_sm = bst.sm;
		bst.prev_blk_gen = bst.blk_gen;
		bst.was_smooth_stamp = u_stamp;
	}

	if (!need_update) {
		// ------------------------------------------------------------------ Step 2: Fast steady-frame path (O(active + wakeups), 0 bytes when stationary)
		// 2a. Advance active smooth blocks
		for (size_t i = gpu_active_smooth_blks_.size(); i-- > 0;) {
			const int32_t bi = gpu_active_smooth_blks_[i];
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			if (size_t(bi) >= snap->blocks.size() || snap->blocks[size_t(bi)].line < 0 ||
					snap->blocks[size_t(bi)].blk_gen != bst.blk_gen) {
				gpu_snap_rem_smooth_blk(bi);
				continue;
			}
			const SnapBlock &sb = snap->blocks[size_t(bi)];
			const int32_t bp0 = place_at_snap(*snap, sb, t0);
			const int32_t bp1 = frac > 0.0 ? place_at_snap(*snap, sb, t0 + 1) : bp0;
			if (std::abs(bp1 - bp0) <= BLEND_FAR) {
				const bool blends = step_blends(bp0, bp1, snap_blend_limit(*snap, sb.line));
				double bplace = blends ? double(bp0) + double(bp1 - bp0) * frac : double(bp0);
				const bool moved = (cfg.back_hold || cfg.ease_on)
						? hold_back_step(bst.sm, *snap, cfg, drawn, sb.line, bplace, true)
						: false;
				if (moved || bst.sm.sh_hold >= 0.0 || bst.sm.sh_lag >= 0.0) {
					gpu_snap_write_blk_const(bst.gpu_slot, sb.line, t0_f, float(bplace));
				} else {
					gpu_snap_rem_smooth_blk(bi);
					gpu_snap_pack_blk_raw(bi, *snap, cfg, t0);
				}
			} else {
				gpu_snap_rem_smooth_blk(bi);
				bst.sm = SmoothState();
				gpu_snap_pack_blk_raw(bi, *snap, cfg, t0);
			}
		}

		// 2b. Advance active smooth recs + woken recs (e.g. future hist transitions or future-born items)
		if (!gpu_active_smooth_recs_.empty() || woken_recs_n > 0) {
			if (gpu_rec_seen_stamp_.size() < gpu_rec_st_.size()) {
				gpu_rec_seen_stamp_.resize(gpu_rec_st_.size(), 0u);
			}
			gpu_steady_rec_list_.clear();
			for (int32_t ri : gpu_active_smooth_recs_) {
				if (gpu_rec_seen_stamp_[size_t(ri)] != u_stamp) {
					gpu_rec_seen_stamp_[size_t(ri)] = u_stamp;
					gpu_steady_rec_list_.push_back(ri);
				}
			}
			for (int32_t ri : gpu_wake_recs_) {
				if (gpu_rec_st_[size_t(ri)].next_wake_t0 <= t0 && gpu_rec_seen_stamp_[size_t(ri)] != u_stamp) {
					gpu_rec_seen_stamp_[size_t(ri)] = u_stamp;
					gpu_steady_rec_list_.push_back(ri);
				}
			}
			for (int32_t ri : gpu_steady_rec_list_) {
				if (size_t(ri) >= gpu_prev_rec_stamp_.size() || gpu_prev_rec_stamp_[size_t(ri)] != gpu_prev_pos_stamp_) {
					if (gpu_rec_st_[size_t(ri)].in_live) {
						gpu_snap_retire_rec(ri, u_stamp);
					} else {
						gpu_snap_set_rec_wake(ri, INT64_MAX);
					}
					continue;
				}
				const int32_t si = gpu_prev_rec_pos_[size_t(ri)];
				const SnapItem &it = snap->items[size_t(si)];
				int32_t cur_line = -1, p0 = 0, p1 = 0;
				double cur_place = -1.0;
				const Entry *e0 = nullptr, *e1 = nullptr;
				const bool ok = eval_item_place_snap(*snap, it, drawn, cur_line, cur_place, e0, e1, p0, p1);
				if (!ok || cur_line < 0 || size_t(cur_line) >= snap_drawn_.size() || !snap_drawn_[size_t(cur_line)]) {
					GpuRecSt &st = gpu_rec_st_[size_t(ri)];
					if (st.in_live) {
						if (!st.smooth_active && st.wake_is_hide) {
							// Shader already hides ek.blk < 0 / off-view line natively: save st.sm with 0 VRAM writes!
							if (st.rec_gen != 0 && !st.sm_saved_hidden) {
								st.sm = gpu_snap_reconstruct_prev_sm(ri, st.rec_gen, u_stamp);
								st.sm_saved_hidden = true;
							}
							st.wake_is_hide = false;
						} else {
							gpu_snap_retire_rec(ri, u_stamp);
						}
					}
					// Check if item will enter a drawn line in the future
					int64_t fwt = INT64_MAX;
					const Entry *ih = snap->entries.data() + it.hist_off;
					for (size_t k = 0; k < size_t(it.hist_n); ++k) {
						const Entry &ek = ih[k];
						if (ek.from > t0 && ek.blk >= 0 && size_t(ek.blk) < snap->blocks.size()) {
							const int32_t bl = snap->blocks[size_t(ek.blk)].line;
							if (bl >= 0 && size_t(bl) < snap_drawn_.size() && snap_drawn_[size_t(bl)]) {
								fwt = std::min(fwt, ek.from);
								break;
							}
						}
					}
					gpu_snap_set_rec_wake(ri, fwt);
					continue;
				}
				SmoothState sm = gpu_snap_reconstruct_prev_sm(ri, it.rec_gen, u_stamp);
				double sm_place = cur_place;
				bool moved = false;
				if (cfg.back_hold || cfg.ease_on) {
					moved = hold_back_step(sm, *snap, cfg, drawn, cur_line, sm_place, cur_place >= 0.0);
				}
				const Entry *ih = snap->entries.data() + it.hist_off;
				const size_t first_e = size_t(e0 - ih);
				const Entry *e1_t1 = entry_at_snap_item(*snap, it, t0 + 1);
				const Entry *e1_t1s = skip_dead_snap_item(*snap, it, e1_t1);
				const bool same_mat_1 = e1_t1 && e1_t1->blk >= 0 && e1_t1->kind == e0->kind && e1_t1->stack == e0->stack;
				bool same_line_blend = (!e1 || e1->blk < 0 || (e1->kind == e0->kind && e1->stack == e0->stack));
				bool mat_blend = false;
				if (e1 && e1->blk >= 0 && size_t(e1->blk) < snap->blocks.size()) {
					const int32_t l1 = snap->blocks[size_t(e1->blk)].line;
					if (l1 >= 0 && size_t(l1) < snap->lines.size()) {
						same_line_blend = same_line_blend && (l1 == cur_line && step_blends(p0, p1, snap_blend_limit(*snap, cur_line)));
					}
				}
				if (e1_t1s && e1_t1s->blk >= 0 && (e1_t1s->kind != e0->kind || e1_t1s->stack != e0->stack) &&
						size_t(e1_t1s->blk) < snap->blocks.size()) {
					const SnapBlock &b1m = snap->blocks[size_t(e1_t1s->blk)];
					if (b1m.line == cur_line && size_t(cur_line) < snap->lines.size()) {
						const int32_t p1m = place_at_snap(*snap, b1m, t0 + 1) + e1_t1s->off;
						if (step_blends(p0, p1m, snap_blend_limit(*snap, cur_line))) {
							mat_blend = true;
							same_line_blend = true;
							p1 = p1m;
						}
					}
				}
				GpuSnapEvalRec ev;
				ev.si = si;
				ev.ri = ri;
				ev.cur_line = cur_line;
				ev.cur_b0 = e0->blk;
				ev.cur_off = e0->off;
				ev.cur_b1 = (e1_t1 && e1_t1->blk >= 0) ? e1_t1->blk : -1;
				ev.first_e = first_e;
				ev.cur_place = cur_place;
				ev.sm_place = sm_place;
				ev.p0 = p0;
				ev.p1 = p1;
				ev.e0_eq_e1 = same_mat_1 && ((e1_t1 == e0) || (e1_t1->blk == e0->blk && e1_t1->off == e0->off));
				ev.same_line_blend = same_line_blend;
				ev.mat_blend = mat_blend;
				ev.moved = moved;
				ev.new_sm = sm;
				gpu_snap_commit_rec(ev, *snap, gsnap.get(), cfg, t0, t0_f);
			}
		}
		// Drain deferred block slot frees (e.g. released synth slots)
		if (!gpu_deferred_free_blk_slots_.empty()) {
			for (int32_t slot : gpu_deferred_free_blk_slots_) {
				gpu_release_blk_slot_raw(slot);
			}
			gpu_deferred_free_blk_slots_.clear();
		}
		gpu_prev_drawn_ = drawn;
		gpu_prev_t0_ = t0;
		gpu_prev_has_drawn_ = true;
	} else {
		// ------------------------------------------------------------------ Step 3: Update-frame path (snapshot changed, view changed, rebase, or block/multi-rec wake)
		if (drawn_new || snap_evl_gen_ != snap->gen) {
			snap_evl_gen_ = snap->gen;
			snap_evl_.clear();
			snap_evm_stamp_++;
			if (snap_evm_stamp_ == 0) {
				snap_evm_stamp_vec_.assign(snap->items.size(), 0u);
				snap_evm_stamp_ = 1;
			} else if (snap_evm_stamp_vec_.size() < snap->items.size()) {
				snap_evm_stamp_vec_.resize(snap->items.size(), 0u);
			}
			const uint32_t evm_st = snap_evm_stamp_;
			for (size_t li = 0; li < snap_drawn_.size() && li < snap->lines.size(); ++li) {
				if (snap_drawn_[li]) {
					const SnapLine &sl = snap->lines[li];
					for (uint32_t q = 0; q < sl.r_n; ++q) {
						snap_evm_stamp_vec_[size_t(snap->lr[size_t(sl.r_off + q)])] = evm_st;
					}
				}
			}
			for (size_t i = 0; i < snap->items.size(); ++i) {
				if (snap_evm_stamp_vec_[i] == evm_st) {
					snap_evl_.push_back(int32_t(i));
				}
			}
		}

		const bool rebuild_pos = drawn_new || snap_changed || gpu_prev_pos_stamp_ == 0;
		uint32_t cur_pstamp = gpu_prev_pos_stamp_;
		if (rebuild_pos) {
			// Build current rec_idx -> snap_items index lookup (stamp-guarded, O(|snap_evl_|))
			gpu_cur_pos_stamp_++;
			if (gpu_cur_pos_stamp_ == 0) {
				gpu_cur_pos_stamp_ = 1;
				std::fill(gpu_cur_rec_stamp_.begin(), gpu_cur_rec_stamp_.end(), 0u);
			}
			if (gpu_cur_rec_stamp_.size() < gpu_rec_st_.size()) {
				gpu_cur_rec_stamp_.resize(gpu_rec_st_.size(), 0u);
				gpu_cur_rec_pos_.resize(gpu_rec_st_.size(), -1);
			}
			cur_pstamp = gpu_cur_pos_stamp_;
			for (int32_t si : snap_evl_) {
				const int32_t ri = snap->items[size_t(si)].rec_idx;
				if (ri >= 0 && size_t(ri) < gpu_cur_rec_stamp_.size()) {
					gpu_cur_rec_stamp_[size_t(ri)] = cur_pstamp;
					gpu_cur_rec_pos_[size_t(ri)] = si;
				}
			}

			// Step 3a: Retire live items no longer in snap_evl_ (or whose rec_gen changed)
			for (size_t i = gpu_live_recs_.size(); i-- > 0;) {
				const int32_t ri = gpu_live_recs_[i];
				const GpuRecSt &st = gpu_rec_st_[size_t(ri)];
				if (gpu_cur_rec_stamp_[size_t(ri)] != cur_pstamp ||
						snap->items[size_t(gpu_cur_rec_pos_[size_t(ri)])].rec_gen != st.rec_gen) {
					gpu_snap_retire_rec(ri, u_stamp);
				}
			}
		}

		// Step 3b: Identify changed / woken / active-smooth / dead blocks + incremental line diff
		if (gpu_rec_drawn_dirty_stamp_.size() < gpu_rec_st_.size()) {
			gpu_rec_drawn_dirty_stamp_.resize(gpu_rec_st_.size(), 0u);
		}
		gpu_line_dirty_tmp_.assign(snap->lines.size(), 0u);
		if (fastpath && !force_full && (drawn_changed || struct_changed)) {
			const bool geo_changed = (gpu_prev_snap_->geo_epoch() != snap->geo_epoch()) || (gpu_geo_gen_sent_ != ggen);
			const TopoSnap *old_topo = gpu_prev_snap_->topo.get();
			const TopoSnap *new_topo = snap->topo.get();
			const size_t n_lines = snap->lines.size();
			for (size_t li = 0; li < n_lines; ++li) {
				bool dirty_line = false;
				if (li >= gpu_prev_snap_->lines.size() || li >= gpu_prev_drawn_mask_.size() ||
						!old_topo || !new_topo || li >= old_topo->lines.size() || li >= new_topo->lines.size()) {
					dirty_line = true; // line added
				} else {
					const uint8_t old_dr = gpu_prev_drawn_mask_[li] ? 1 : 0;
					const uint8_t new_dr = snap_drawn_[li] ? 1 : 0;
					if (old_dr != new_dr) {
						dirty_line = true; // snap_drawn_ flipped
					} else if (struct_changed || geo_changed) {
						const TopoLine &old_sl = old_topo->lines[li];
						const TopoLine &new_sl = new_topo->lines[li];
						if (geo_changed || old_sl.p_n != new_sl.p_n || old_sl.length != new_sl.length ||
								old_sl.speed != new_sl.speed || old_sl.p_off + old_sl.p_n > old_topo->pieces.size() ||
								new_sl.p_off + new_sl.p_n > new_topo->pieces.size()) {
							dirty_line = true;
						} else {
							for (uint32_t q = 0; q < new_sl.p_n; ++q) {
								const SnapPiece &osp = old_topo->pieces[size_t(old_sl.p_off + q)];
								const SnapPiece &nsp = new_topo->pieces[size_t(new_sl.p_off + q)];
								if (osp.piece_id != nsp.piece_id || osp.off != nsp.off || osp.len != nsp.len) {
									dirty_line = true;
									break;
								}
							}
						}
					}
				}
				if (dirty_line) {
					gpu_line_dirty_tmp_[li] = 1u;
					const SnapLine &sl = snap->lines[li];
					for (uint32_t q = 0; q < sl.r_n; ++q) {
						const int32_t si = snap->lr[size_t(sl.r_off + q)];
						if (si >= 0 && size_t(si) < snap->items.size()) {
							const int32_t ri = snap->items[size_t(si)].rec_idx;
							if (ri >= 0 && size_t(ri) < gpu_rec_drawn_dirty_stamp_.size()) {
								gpu_rec_drawn_dirty_stamp_[size_t(ri)] = u_stamp;
							}
						}
					}
				}
			}
		}
		if (gpu_blk_changed_stamp_.size() < gpu_blk_st_.size()) {
			gpu_blk_changed_stamp_.resize(gpu_blk_st_.size(), 0u);
		}
		if (gpu_blk_skipped_stamp_.size() < gpu_blk_st_.size()) {
			gpu_blk_skipped_stamp_.resize(gpu_blk_st_.size(), 0u);
		}
		for (int32_t bi : gpu_woken_blks_tmp_) {
			gpu_blk_changed_stamp_[size_t(bi)] = u_stamp;
		}
		for (size_t i = 0; i < gpu_live_blks_.size(); ++i) {
			const int32_t bi = gpu_live_blks_[i];
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			if (size_t(bi) >= snap->blocks.size()) {
				gpu_blk_changed_stamp_[size_t(bi)] = u_stamp;
				continue;
			}
			const SnapBlock &sb = snap->blocks[size_t(bi)];
			if (sb.line < 0 || sb.blk_gen != bst.blk_gen) {
				if (bst.gpu_slot >= 0) {
					gpu_deferred_free_blk_slots_.push_back(bst.gpu_slot);
					bst.gpu_slot = -1;
				}
				bst.ref_cnt = 0;
				gpu_snap_rem_smooth_blk(bi);
				gpu_snap_set_blk_wake(bi, INT64_MAX);
				bst.blk_gen = sb.blk_gen;
				bst.mod_seq = 0;
				bst.line = sb.line;
				bst.sm = SmoothState();
				bst.min_smooth_off = INT32_MAX;
				gpu_blk_changed_stamp_[size_t(bi)] = u_stamp;
				gpu_mv_mark_blk_bumped(bi);
				continue;
			}
			const bool dr = size_t(sb.line) < snap_drawn_.size() && snap_drawn_[size_t(sb.line)] != 0;
			const bool line_dirty = fastpath && ((size_t(sb.line) < gpu_line_dirty_tmp_.size() && gpu_line_dirty_tmp_[size_t(sb.line)] != 0) ||
					(sb.line != bst.line));
			if (force_full || !dr || line_dirty || bst.smooth_active || bst.kf_wake_t0 <= t0 || t0 < gpu_prev_t0_) {
				gpu_blk_changed_stamp_[size_t(bi)] = u_stamp;
			} else if (sb.mod_seq != bst.mod_seq) {
				// Future-KF / retire fast path: if p(t0) and p(t0+1) are unchanged from gpu_prev_snap_,
				// repack only this block's 1 slot (often 0 bytes via memcmp) without waking its items!
				bool future_only = false;
				if (gpu_prev_snap_ && size_t(bi) < gpu_prev_snap_->blocks.size() && bst.gpu_slot >= 0 && sb.kf_n > 0) {
					const SnapBlock &psb = gpu_prev_snap_->blocks[size_t(bi)];
					if (psb.blk_gen == sb.blk_gen && psb.line == sb.line && psb.kf_n > 0) {
						const int32_t old_p0 = place_at_snap(*gpu_prev_snap_, psb, t0);
						const int32_t old_p1 = place_at_snap(*gpu_prev_snap_, psb, t0 + 1);
						const int32_t new_p0 = place_at_snap(*snap, sb, t0);
						const int32_t new_p1 = place_at_snap(*snap, sb, t0 + 1);
						if (old_p0 == new_p0 && old_p1 == new_p1) {
							bst.mod_seq = sb.mod_seq;
							gpu_snap_pack_blk_raw(bi, *snap, cfg, t0);
							if (bst.kf_wake_t0 > t0) {
								future_only = true;
							}
						}
					}
				}
				if (!future_only) {
					gpu_blk_changed_stamp_[size_t(bi)] = u_stamp;
				}
			}
		}

		// Collect non-skippable items from snap_evl_ (delta-filtered by line_mod_gen + woken/smooth sets when possible)
		gpu_eval_si_list_.clear();
		auto eval_consider_si = [&](int32_t si) {
			const SnapItem &it = snap->items[size_t(si)];
			const int32_t ri = it.rec_idx;
			GpuRecSt &st = gpu_rec_st_[size_t(ri)];
			bool can_skip = !force_full && t0 >= gpu_prev_t0_ && st.in_live && !st.sm_saved_hidden &&
					(!fastpath || gpu_rec_drawn_dirty_stamp_[size_t(ri)] != u_stamp) &&
					st.rec_gen == it.rec_gen && st.mod_seq == it.mod_seq &&
					!st.smooth_active && st.next_wake_t0 > t0;
			int32_t skip_b0 = st.bound_blk;
			int32_t skip_b1 = -1;
			if (can_skip) {
				const Entry *e0_chk = skip_dead_snap_item(*snap, it, entry_at_snap_item(*snap, it, t0));
				if (!e0_chk || e0_chk->blk < 0 || size_t(e0_chk->blk) >= snap->blocks.size() ||
						e0_chk->kind != st.kind || e0_chk->stack != st.stack ||
						snap->blocks[size_t(e0_chk->blk)].line != st.gpu_line0) {
					can_skip = false;
				}
			}
			if (can_skip) {
				if (st.ref_blks[1] < 0 && st.ref_blks[2] < 0 && st.ref_blks[3] < 0) {
					can_skip = (skip_b0 >= 0 && size_t(skip_b0) < snap->blocks.size() &&
							snap->blocks[size_t(skip_b0)].blk_gen == st.bound_blk_gen &&
							gpu_blk_changed_stamp_[size_t(skip_b0)] != u_stamp);
				} else {
					for (int k = 0; k < HIST && can_skip; ++k) {
						const int32_t rb = st.ref_blks[k];
						if (rb < 0) {
							continue;
						}
						if (size_t(rb) >= snap->blocks.size() || snap->blocks[size_t(rb)].blk_gen != st.ref_blk_gen[k] ||
								gpu_blk_changed_stamp_[size_t(rb)] == u_stamp) {
							can_skip = false;
						}
					}
					if (can_skip) {
						const Entry *e0 = entry_at_snap_item(*snap, it, t0);
						if (!e0 || e0->blk < 0 || size_t(e0->blk) >= snap->blocks.size()) {
							can_skip = false;
						} else {
							const int32_t l0 = snap->blocks[size_t(e0->blk)].line;
							if (l0 < 0 || size_t(l0) >= snap_drawn_.size() || !snap_drawn_[size_t(l0)]) {
								can_skip = false;
							} else {
								skip_b0 = e0->blk;
								if (skip_b0 != st.bound_blk || e0->off != st.bound_off) {
									st.bound_blk = skip_b0;
									st.bound_blk_gen = snap->blocks[size_t(skip_b0)].blk_gen;
									st.bound_off = e0->off;
								}
								const Entry *e1 = entry_at_snap_item(*snap, it, t0 + 1);
								if (e1 && e1->blk >= 0 && e1->blk != skip_b0) {
									skip_b1 = e1->blk;
								}
							}
						}
					}
				}
			}
			if (can_skip) {
				if (skip_b0 >= 0 && size_t(skip_b0) < gpu_blk_skipped_stamp_.size()) {
					gpu_blk_skipped_stamp_[size_t(skip_b0)] = u_stamp;
				}
				if (skip_b1 >= 0 && size_t(skip_b1) < gpu_blk_skipped_stamp_.size()) {
					gpu_blk_skipped_stamp_[size_t(skip_b1)] = u_stamp;
				}
			} else {
				gpu_eval_si_list_.push_back(si);
			}
		};

		const bool can_delta_eval = snap_delta_on_.load(std::memory_order_acquire) &&
				!force_full && !drawn_changed && !struct_changed && t0 >= gpu_prev_t0_ && gpu_prev_snap_ &&
				snap->line_mod_gen.size() == snap->lines.size() &&
				gpu_prev_line_mod_gen_.size() == snap->lines.size();
		if (can_delta_eval) {
			if (gpu_rec_seen_stamp_.size() < gpu_rec_st_.size()) {
				gpu_rec_seen_stamp_.resize(gpu_rec_st_.size(), 0u);
			}
			const size_t n_lines = snap->lines.size();
			const size_t gbase = size_t(std::max<int32_t>(snap->ghost_base(), 0));
			for (size_t li = 0; li < n_lines; ++li) {
				if (snap->line_mod_gen[li] != gpu_prev_line_mod_gen_[li] || li >= gbase) {
					gpu_line_dirty_tmp_[li] = 1u;
				}
			}
			auto mark_blk_line_dirty = [&](int32_t bi) {
				if (bi >= 0 && size_t(bi) < gpu_blk_st_.size() && gpu_blk_changed_stamp_[size_t(bi)] == u_stamp) {
					const int32_t bl = gpu_blk_st_[size_t(bi)].line;
					if (bl >= 0 && size_t(bl) < n_lines) {
						gpu_line_dirty_tmp_[size_t(bl)] = 1u;
					}
					if (size_t(bi) < snap->blocks.size()) {
						const int32_t sbl = snap->blocks[size_t(bi)].line;
						if (sbl >= 0 && size_t(sbl) < n_lines) {
							gpu_line_dirty_tmp_[size_t(sbl)] = 1u;
						}
					}
				}
			};
			for (int32_t bi : gpu_woken_blks_tmp_) {
				mark_blk_line_dirty(bi);
			}
			for (int32_t bi : gpu_live_blks_) {
				mark_blk_line_dirty(bi);
			}
			for (size_t li = 0; li < n_lines; ++li) {
				if (!snap_drawn_[li] || !gpu_line_dirty_tmp_[li]) {
					continue;
				}
				const SnapLine &sl = snap->lines[li];
				for (uint32_t q = 0; q < sl.r_n; ++q) {
					const int32_t si = snap->lr[size_t(sl.r_off + q)];
					const int32_t ri = snap->items[size_t(si)].rec_idx;
					if (ri >= 0 && size_t(ri) < gpu_rec_seen_stamp_.size() && gpu_rec_seen_stamp_[size_t(ri)] != u_stamp) {
						gpu_rec_seen_stamp_[size_t(ri)] = u_stamp;
						eval_consider_si(si);
					}
				}
			}
			const auto &pos_stamps = rebuild_pos ? gpu_cur_rec_stamp_ : gpu_prev_rec_stamp_;
			const auto &pos_idx = rebuild_pos ? gpu_cur_rec_pos_ : gpu_prev_rec_pos_;
			for (int32_t ri : gpu_active_smooth_recs_) {
				if (ri >= 0 && size_t(ri) < gpu_rec_seen_stamp_.size() && gpu_rec_seen_stamp_[size_t(ri)] != u_stamp &&
						size_t(ri) < pos_stamps.size() && pos_stamps[size_t(ri)] == cur_pstamp) {
					gpu_rec_seen_stamp_[size_t(ri)] = u_stamp;
					eval_consider_si(pos_idx[size_t(ri)]);
				}
			}
			for (int32_t ri : gpu_wake_recs_) {
				if (ri >= 0 && size_t(ri) < gpu_rec_st_.size() && gpu_rec_st_[size_t(ri)].next_wake_t0 <= t0 &&
						size_t(ri) < gpu_rec_seen_stamp_.size() && gpu_rec_seen_stamp_[size_t(ri)] != u_stamp &&
						size_t(ri) < pos_stamps.size() && pos_stamps[size_t(ri)] == cur_pstamp) {
					gpu_rec_seen_stamp_[size_t(ri)] = u_stamp;
					eval_consider_si(pos_idx[size_t(ri)]);
				}
			}
		} else {
			for (int32_t si : snap_evl_) {
				eval_consider_si(si);
			}
		}

		// Step 3c: Evaluate items, run exact hold_back_step, and vote for block-level smoothing
		gpu_eval_tmp_.clear();
		if (gpu_blk_vote_idx_stamp_.size() < gpu_blk_st_.size()) {
			gpu_blk_vote_idx_stamp_.resize(gpu_blk_st_.size(), 0u);
			gpu_blk_vote_idx_.resize(gpu_blk_st_.size(), -1);
		}
		size_t votes_n = 0;
		auto add_blk_vote = [&](int32_t bi, double blk_place, const SmoothState &sm) {
			if (gpu_blk_vote_idx_stamp_[size_t(bi)] != u_stamp) {
				gpu_blk_vote_idx_stamp_[size_t(bi)] = u_stamp;
				const int32_t vi = int32_t(votes_n++);
				gpu_blk_vote_idx_[size_t(bi)] = vi;
				if (size_t(vi) >= gpu_blk_votes_.size()) {
					gpu_blk_votes_.emplace_back();
				}
				gpu_blk_votes_[size_t(vi)].bi = bi;
				gpu_blk_votes_[size_t(vi)].bins.clear();
			}
			GpuBlkSmoothVote &v = gpu_blk_votes_[size_t(gpu_blk_vote_idx_[size_t(bi)])];
			for (GpuSmoothBin &b : v.bins) {
				if (std::fabs(b.blk_place - blk_place) < 1e-4 && b.sh_hold == sm.sh_hold &&
						b.sh_lag == sm.sh_lag && b.sh_drawn == sm.sh_drawn) {
					b.count++;
					return;
				}
			}
			v.bins.push_back({ blk_place, sm.sh_drawn, sm.sh_hold, sm.sh_lag, 1 });
		};

		for (int32_t si : gpu_eval_si_list_) {
			const SnapItem &it = snap->items[size_t(si)];
			const int32_t ri = it.rec_idx;
			int32_t cur_line = -1, p0 = 0, p1 = 0;
			double cur_place = -1.0;
			const Entry *e0 = nullptr, *e1 = nullptr;
			const bool ok = eval_item_place_snap(*snap, it, drawn, cur_line, cur_place, e0, e1, p0, p1);
			if (!ok || cur_line < 0 || size_t(cur_line) >= snap_drawn_.size() || !snap_drawn_[size_t(cur_line)]) {
				if (gpu_rec_st_[size_t(ri)].in_live) {
					gpu_snap_retire_rec(ri, u_stamp);
				}
				// Schedule future wake if item will spawn/enter a drawn line later in this snapshot
				int64_t fwt = INT64_MAX;
				const Entry *ih = snap->entries.data() + it.hist_off;
				for (size_t k = 0; k < size_t(it.hist_n); ++k) {
					const Entry &ek = ih[k];
					if (ek.from > t0 && ek.blk >= 0 && size_t(ek.blk) < snap->blocks.size()) {
						const int32_t bl = snap->blocks[size_t(ek.blk)].line;
						if (bl >= 0 && size_t(bl) < snap_drawn_.size() && snap_drawn_[size_t(bl)]) {
							fwt = std::min(fwt, ek.from);
							break;
						}
					}
				}
				gpu_snap_set_rec_wake(ri, fwt);
				continue;
			}
			SmoothState sm = gpu_snap_reconstruct_prev_sm(ri, it.rec_gen, u_stamp);
			double sm_place = cur_place;
			bool moved = false;
			if (cfg.back_hold || cfg.ease_on) {
				moved = hold_back_step(sm, *snap, cfg, drawn, cur_line, sm_place, cur_place >= 0.0);
			}
			const Entry *ih = snap->entries.data() + it.hist_off;
			const size_t first_e = size_t(e0 - ih);
			const Entry *e1_t1 = entry_at_snap_item(*snap, it, t0 + 1);
			const Entry *e1_t1s = skip_dead_snap_item(*snap, it, e1_t1);
			const bool same_mat_1 = e1_t1 && e1_t1->blk >= 0 && e1_t1->kind == e0->kind && e1_t1->stack == e0->stack;
			const bool e0_eq_e1 = same_mat_1 && ((e1_t1 == e0) || (e1_t1->blk == e0->blk && e1_t1->off == e0->off));
			const int32_t cur_b0 = e0->blk;
			const int32_t cur_b1 = (e1_t1 && e1_t1->blk >= 0) ? e1_t1->blk : -1;
			bool same_line_blend = (!e1 || e1->blk < 0 || (e1->kind == e0->kind && e1->stack == e0->stack));
			bool mat_blend = false;
			if (e1 && e1->blk >= 0 && size_t(e1->blk) < snap->blocks.size()) {
				const int32_t l1 = snap->blocks[size_t(e1->blk)].line;
				if (l1 >= 0 && size_t(l1) < snap->lines.size()) {
					same_line_blend = same_line_blend && (l1 == cur_line && step_blends(p0, p1, snap_blend_limit(*snap, cur_line)));
				}
			}
			if (e1_t1s && e1_t1s->blk >= 0 && (e1_t1s->kind != e0->kind || e1_t1s->stack != e0->stack) &&
					size_t(e1_t1s->blk) < snap->blocks.size()) {
				const SnapBlock &b1m = snap->blocks[size_t(e1_t1s->blk)];
				if (b1m.line == cur_line && size_t(cur_line) < snap->lines.size()) {
					const int32_t p1m = place_at_snap(*snap, b1m, t0 + 1) + e1_t1s->off;
					if (step_blends(p0, p1m, snap_blend_limit(*snap, cur_line))) {
						mat_blend = true;
						same_line_blend = true;
						p1 = p1m;
					}
				}
			}

			GpuSnapEvalRec ev;
			ev.si = si;
			ev.ri = ri;
			ev.cur_line = cur_line;
			ev.cur_b0 = cur_b0;
			ev.cur_off = e0->off;
			ev.cur_b1 = cur_b1;
			ev.first_e = first_e;
			ev.cur_place = cur_place;
			ev.sm_place = sm_place;
			ev.p0 = p0;
			ev.p1 = p1;
			ev.e0_eq_e1 = e0_eq_e1;
			ev.same_line_blend = same_line_blend;
			ev.mat_blend = mat_blend;
			ev.moved = moved;
			ev.new_sm = sm;
			gpu_eval_tmp_.push_back(ev);

			const bool self_smooth = moved || sm.sh_hold >= 0.0 || sm.sh_lag >= 0.0;
			if (cfg.smooth_mode != SMOOTH_STRICT && self_smooth && cur_place >= 0.0 && p1 >= 0 && e0_eq_e1 && cur_b0 >= 0 && size_t(cur_b0) < gpu_blk_st_.size()) {
				const bool blk_eligible = size_t(cur_b0) >= gpu_blk_skipped_stamp_.size() || gpu_blk_skipped_stamp_[size_t(cur_b0)] != u_stamp;
				if (blk_eligible) {
					add_blk_vote(cur_b0, sm_place - double(e0->off), sm);
				}
			}
		}

		// Step 3d: Commit block states (voted-smooth blocks first, then changed/woken raw blocks)
		if (gpu_blk_voted_stamp_.size() < gpu_blk_st_.size()) {
			gpu_blk_voted_stamp_.resize(gpu_blk_st_.size(), 0u);
		}
		for (size_t vi = 0; vi < votes_n; ++vi) {
			const GpuBlkSmoothVote &v = gpu_blk_votes_[vi];
			const GpuSmoothBin *best = nullptr;
			for (const GpuSmoothBin &b : v.bins) {
				if (!best || b.count > best->count) {
					best = &b;
				}
			}
			if (!best || best->count < 2) {
				continue;
			}
			const int32_t bi = v.bi;
			const SnapBlock &sb = snap->blocks[size_t(bi)];
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			if (bst.gpu_slot < 0) {
				bst.gpu_slot = gpu_alloc_blk_slot();
				gpu_snap_add_live_blk(bi);
			}
			bst.blk_gen = sb.blk_gen;
			bst.mod_seq = sb.mod_seq;
			bst.line = sb.line;
			bst.min_smooth_off = INT32_MAX;
			bst.sm = { 0, sb.line, best->blk_place, best->sh_drawn, best->sh_hold, best->sh_lag };
			gpu_snap_add_smooth_blk(bi);
			gpu_snap_set_blk_wake(bi, INT64_MAX);
			gpu_snap_write_blk_const(bst.gpu_slot, sb.line, t0_f, float(best->blk_place));
			gpu_blk_voted_stamp_[size_t(bi)] = u_stamp;
		}

		for (size_t i = 0; i < gpu_live_blks_.size(); ++i) {
			const int32_t bi = gpu_live_blks_[i];
			if (gpu_blk_changed_stamp_[size_t(bi)] != u_stamp || gpu_blk_voted_stamp_[size_t(bi)] == u_stamp) {
				continue;
			}
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			gpu_snap_rem_smooth_blk(bi);
			if (size_t(bi) >= snap->blocks.size() || snap->blocks[size_t(bi)].line < 0 || snap->blocks[size_t(bi)].kf_n == 0) {
				gpu_snap_set_blk_wake(bi, INT64_MAX);
				continue;
			}
			const SnapBlock &sb = snap->blocks[size_t(bi)];
			const bool dr = size_t(sb.line) < snap_drawn_.size() && snap_drawn_[size_t(sb.line)] != 0;
			if (!dr && bst.ref_cnt == 0) {
				gpu_snap_set_blk_wake(bi, INT64_MAX);
				continue;
			}
			if (bst.gpu_slot < 0) {
				bst.gpu_slot = gpu_alloc_blk_slot();
			}
			bst.blk_gen = sb.blk_gen;
			bst.mod_seq = sb.mod_seq;
			bst.line = sb.line;
			gpu_snap_pack_blk_raw(bi, *snap, cfg, t0);
		}

		// Step 3e: Commit item states
		for (const GpuSnapEvalRec &ev : gpu_eval_tmp_) {
			gpu_snap_commit_rec(ev, *snap, gsnap.get(), cfg, t0, t0_f);
		}

		// Step 3f: Free unreferenced blocks and drain deferred slot frees
		for (size_t i = gpu_live_blks_.size(); i-- > 0;) {
			const int32_t bi = gpu_live_blks_[i];
			GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
			if (bst.ref_cnt <= 0) {
				if (bst.gpu_slot >= 0) {
					gpu_release_blk_slot_raw(bst.gpu_slot);
					bst.gpu_slot = -1;
				}
				gpu_snap_rem_smooth_blk(bi);
				gpu_snap_set_blk_wake(bi, INT64_MAX);
				gpu_snap_rem_live_blk(bi);
			}
		}
		if (!gpu_deferred_free_blk_slots_.empty()) {
			for (int32_t slot : gpu_deferred_free_blk_slots_) {
				gpu_release_blk_slot_raw(slot);
			}
			gpu_deferred_free_blk_slots_.clear();
		}

		// Step 3g: Save previous-frame snapshot state
		gpu_prev_snap_ = snap;
		gpu_prev_line_mod_gen_ = snap->line_mod_gen;
		gpu_prev_drawn_ = drawn;
		gpu_prev_t0_ = t0;
		gpu_prev_has_drawn_ = true;
		gpu_last_snap_gen_ = snap->gen;
		gpu_last_kinds_gen_ = cfg.kinds_gen;
		gpu_prev_drawn_mask_ = snap_drawn_;
		if (rebuild_pos) {
			gpu_prev_pos_stamp_ = cur_pstamp;
			gpu_prev_rec_stamp_.swap(gpu_cur_rec_stamp_);
			gpu_prev_rec_pos_.swap(gpu_cur_rec_pos_);
		}
	}

	// Step 4: Sliced LOD re-banding (over live visible recs only, using FrameCfg from view_mx_)
	const int rebanded = gpu_snap_sweep_bands(*snap, gsnap.get(), cfg, t0);

	// Step 5: Rebuild lines & geo textures only when changed (purely from EvalSnap + GeoSnap)
	const bool need_geo = (gpu_geo_gen_sent_ != ggen) || (gpu_struct_key_sent_ != snap->struct_key()) || gpu_geo_buf_.empty();
	const bool need_lines = need_geo || (gpu_lines_drawn_ != snap_drawn_) || gpu_lines_buf_.empty() || gpu_lines_limit_sent_ != blend_limit_for(0);
	Ref<Image> geo_img, lines_img;
	bool bounds_changed = false;
	if (need_geo || need_lines) {
		gpu_snap_rebuild_geo_and_lines(*snap, gsnap.get(), cfg, need_geo, need_lines, fastpath, geo_img, lines_img, bounds_changed);
	}

	// Step 6: Kind compaction, tight per-kind bounds & changed kind metadata
	const bool tight_bounds = gpu_tight_bounds_.load(std::memory_order_acquire);
	const int compact_cd = gpu_compact_tight_.load(std::memory_order_acquire) ? 30 : COMPACT_COOLDOWN;
	int64_t total_used = 0;
	for (auto &kv : gpu_kinds_) {
		GpuKind &gk = kv.second;
		if (gpu_want_compact(gk)) {
			gk.shrink_frames++;
			if (gk.shrink_frames >= compact_cd) {
				gpu_snap_compact_kind(gk);
			}
		} else {
			gk.shrink_frames = 0;
		}
		if (tight_bounds) {
			if (gk.used > 0 && (gk.bounds_dirty || !gk.bounds_valid)) {
				const AABB raw = gpu_compute_kind_bounds(gk, snap.get(), cfg.height);
				const float vol_old = aabb_volume(gk.bounds);
				const float vol_new = aabb_volume(raw);
				if (!gk.bounds_valid || !gk.bounds.encloses(raw) || vol_old > 4.0f * vol_new + 256.0f) {
					gk.bounds = AABB(raw.position - Vector3(2.0f, 0.0f, 2.0f), raw.size + Vector3(4.0f, 0.0f, 4.0f));
					gk.bounds_valid = true;
				}
				gk.bounds_dirty = false;
			} else if (gk.used <= 0) {
				gk.bounds = AABB();
				gk.bounds_valid = false;
				gk.bounds_dirty = false;
			}
		}
		total_used += gk.used;
		const AABB want_bounds = tight_bounds ? gk.bounds : gpu_bounds_;
		const bool b_diff = gk.top > 0 && want_bounds != gk.sent_bounds;
		if ((gk.base != gk.sent_base || gk.top != gk.sent_top || gk.cap != gk.sent_cap || b_diff) && !(gk.sent_top <= 0 && gk.top == 0)) {
			gk.sent_base = gk.base;
			gk.sent_top = gk.top;
			gk.sent_cap = gk.cap;
			gk.sent_bounds = want_bounds;
			GpuKindDelta kd;
			kd.key = kv.first;
			kd.base = gk.base;
			kd.top = gk.top;
			kd.cap = gk.cap;
			kd.bounds = gk.sent_bounds;
			out.kinds.push_back(kd);
		}
		gk.meta_dirty = false;
	}

	// Step 7: Optional Band <= mv_max_band MV buffers (lock-free, purely from EvalSnap + gpu_* tables)
	const bool use_mv_uid = gpu_mv_uid_.load(std::memory_order_acquire);
	if (fastpath && !gpu_prev_fastpath_) {
		gpu_mv_invalidate_all(!use_mv_uid);
	gpu_prev_line_mod_gen_.clear();
	snap_evm_stamp_vec_.clear();
	snap_evm_stamp_ = 0;
	}
	gpu_prev_fastpath_ = fastpath;
	const float raw_jump = draw_jump_.load(std::memory_order_relaxed);
	const float cur_jump = draw_jump_hold_.load(std::memory_order_relaxed) ? -raw_jump : raw_jump;
	if (cur_jump != gpu_mv_prev_draw_jump_ || cfg.height != gpu_mv_prev_height_ || gpu_mv_prev_limit_ != blend_limit_for(0)) {
		gpu_mv_prev_draw_jump_ = cur_jump;
		gpu_mv_prev_limit_ = blend_limit_for(0);
		gpu_mv_prev_height_ = cfg.height;
		if (fastpath) {
			gpu_mv_invalidate_all(!use_mv_uid);
	gpu_prev_line_mod_gen_.clear();
	snap_evm_stamp_vec_.clear();
	snap_evm_stamp_ = 0;
		}
	}
	if (fastpath) {
		if (!gpu_mv_dirty_all_ && !gpu_mv_bumped_blks_.empty()) {
			for (int32_t bi : gpu_mv_bumped_blks_) {
				if (bi < 0 || size_t(bi) >= gpu_blk_st_.size()) {
					continue;
				}
				for (int64_t kkey : gpu_blk_st_[size_t(bi)].mv_watch_kinds) {
					auto kit = gpu_kinds_.find(kkey);
					if (kit != gpu_kinds_.end()) {
						kit->second.mv_blk_dirty = true;
					}
				}
			}
		}
	}
	gpu_mv_bumped_blks_.clear();
	gpu_mv_bump_stamp_++;
	if (gpu_mv_bump_stamp_ == 0) {
		gpu_mv_bump_stamp_ = 1;
		for (GpuBlkSt &bst : gpu_blk_st_) {
			bst.mv_bumped_stamp = 0;
		}
	}
	int64_t mv_kind_scans_delta = 0;
	int64_t mv_slot_evals_delta = 0;
	if (mv_on) {
		std::vector<float> &tmp = gpu_s_mv_tmp_;
		tmp.clear();
		if (fastpath) {
			if (gpu_mv_dirty_all_) {
				gpu_mv_invalidate_all(!use_mv_uid);
	gpu_prev_line_mod_gen_.clear();
	snap_evm_stamp_vec_.clear();
	snap_evm_stamp_ = 0;
				gpu_mv_dirty_all_ = false;
			}
			gpu_mv_eval_stamp_++;
			if (gpu_mv_eval_stamp_ == 0) {
				gpu_mv_eval_stamp_ = 1;
				std::fill(gpu_mv_eval_rec_stamp_.begin(), gpu_mv_eval_rec_stamp_.end(), 0ull);
			}
			if (gpu_mv_eval_rec_stamp_.size() < gpu_rec_st_.size()) {
				gpu_mv_eval_rec_stamp_.resize(gpu_rec_st_.size(), 0ull);
				gpu_mv_eval_rec_.resize(gpu_rec_st_.size());
			}
			const uint64_t cur_mv_stamp = gpu_mv_eval_stamp_;
			auto get_rec_eval = [&](int32_t ri) -> GpuMvPrimaryEval & {
				if (gpu_mv_eval_rec_stamp_[size_t(ri)] != cur_mv_stamp) {
					gpu_mv_eval_rec_stamp_[size_t(ri)] = cur_mv_stamp;
					gpu_mv_eval_rec_[size_t(ri)] = GpuMvPrimaryEval();
				}
				return gpu_mv_eval_rec_[size_t(ri)];
			};
			auto classify_primary = [&](int32_t ri, bool &out_moving, int32_t &out_blk0, uint32_t &out_blk_ver, int64_t &out_valid_until) {
				if (ri < 0 || size_t(ri) >= gpu_rec_st_.size()) {
					out_moving = false;
					out_blk0 = -1;
					out_blk_ver = 0;
					out_valid_until = INT64_MAX;
					return;
				}
				GpuMvPrimaryEval &rec = get_rec_eval(ri);
				if (rec.cls_done) {
					out_moving = rec.cls_moving;
					out_blk0 = rec.cls_blk0;
					out_blk_ver = rec.cls_blk_ver;
					out_valid_until = rec.cls_valid_until;
					return;
				}
				rec.cls_done = true;
				rec.cls_moving = false;
				rec.cls_blk0 = -1;
				rec.cls_blk_ver = 0;
				rec.cls_valid_until = INT64_MAX;
				const GpuRecSt &st = gpu_rec_st_[size_t(ri)];
				if (!st.in_live) {
					out_moving = false;
					out_blk0 = -1;
					out_blk_ver = 0;
					out_valid_until = INT64_MAX;
					return;
				}
				if (st.smooth_active) {
					rec.cls_moving = true;
					rec.cls_valid_until = INT64_MIN;
					out_moving = true;
					out_blk0 = -1;
					out_blk_ver = 0;
					out_valid_until = INT64_MIN;
					return;
				}
				if (size_t(ri) >= gpu_prev_rec_stamp_.size() || gpu_prev_rec_stamp_[size_t(ri)] != gpu_prev_pos_stamp_) {
					out_moving = false;
					out_blk0 = -1;
					out_blk_ver = 0;
					out_valid_until = INT64_MAX;
					return;
				}
				const int32_t si = gpu_prev_rec_pos_[size_t(ri)];
				if (si < 0 || size_t(si) >= snap->items.size()) {
					out_moving = false;
					out_blk0 = -1;
					out_blk_ver = 0;
					out_valid_until = INT64_MAX;
					return;
				}
				const SnapItem &it = snap->items[size_t(si)];
				const Entry *ih = snap->entries.data() + it.hist_off;
				const size_t nh = size_t(it.hist_n);
				const Entry *e0 = entry_at_snap_item(*snap, it, t0);
				if (!e0 || e0->blk < 0 || size_t(e0->blk) >= snap->blocks.size()) {
					int64_t nht = INT64_MAX;
					if (!e0 && nh > 0 && ih[0].from > t0) {
						nht = std::max(t0, ih[0].from - 2);
					} else if (e0) {
						const size_t fe = size_t(e0 - ih);
						if (fe + 1 < nh) {
							nht = std::max(t0, ih[fe + 1].from - 2);
						}
					}
					rec.cls_valid_until = nht;
					out_moving = false;
					out_blk0 = -1;
					out_blk_ver = 0;
					out_valid_until = nht;
					return;
				}
				const int32_t bi = e0->blk;
				const SnapBlock &b0 = snap->blocks[size_t(bi)];
				const size_t first_e = size_t(e0 - ih);
				if (b0.line < 0 || size_t(b0.line) >= snap_drawn_.size() || !snap_drawn_[size_t(b0.line)]) {
					int64_t nht = INT64_MAX;
					for (size_t k = first_e + 1; k < nh; ++k) {
						if (ih[k].blk != bi || ih[k].off != e0->off) {
							nht = std::max(t0, ih[k].from - 2);
							break;
						}
					}
					rec.cls_blk0 = bi;
					rec.cls_blk_ver = size_t(bi) < gpu_blk_st_.size() ? gpu_blk_st_[size_t(bi)].mv_ver : 0;
					rec.cls_valid_until = nht;
					out_moving = false;
					out_blk0 = rec.cls_blk0;
					out_blk_ver = rec.cls_blk_ver;
					out_valid_until = nht;
					return;
				}
				if (size_t(bi) < gpu_blk_st_.size() && gpu_blk_st_[size_t(bi)].smooth_active) {
					rec.cls_moving = true;
					rec.cls_blk0 = bi;
					rec.cls_blk_ver = gpu_blk_st_[size_t(bi)].mv_ver;
					rec.cls_valid_until = INT64_MIN;
					out_moving = true;
					out_blk0 = rec.cls_blk0;
					out_blk_ver = rec.cls_blk_ver;
					out_valid_until = INT64_MIN;
					return;
				}
				const Entry *e1 = entry_at_snap_item(*snap, it, t0 + 1);
				if (!e1 || e1->blk != bi || e1->off != e0->off ||
						place_at_snap(*snap, b0, t0) != place_at_snap(*snap, b0, t0 + 1)) {
					rec.cls_moving = true;
					rec.cls_blk0 = bi;
					rec.cls_blk_ver = size_t(bi) < gpu_blk_st_.size() ? gpu_blk_st_[size_t(bi)].mv_ver : 0;
					rec.cls_valid_until = INT64_MIN;
					out_moving = true;
					out_blk0 = rec.cls_blk0;
					out_blk_ver = rec.cls_blk_ver;
					out_valid_until = INT64_MIN;
					return;
				}
				int64_t hist_until = INT64_MAX;
				for (size_t k = first_e + 1; k < nh; ++k) {
					if (ih[k].blk != bi || ih[k].off != e0->off) {
						hist_until = std::max(t0, ih[k].from - 2);
						break;
					}
				}
				GpuBlkSt &bst = gpu_blk_st_[size_t(bi)];
				if (bst.mv_cache_t0 > t0 || t0 > bst.mv_static_until || bst.mv_cache_t0 == INT64_MIN) {
					const KF *kfs = snap->kfs.data() + b0.kf_off;
					uint32_t act = 0;
					if (b0.kf_n > 1) {
						uint32_t lo_k = 0, hi_k = b0.kf_n;
						while (lo_k + 1 < hi_k) {
							const uint32_t mid = lo_k + (hi_k - lo_k) / 2;
							if (kfs[mid].t <= t0) {
								lo_k = mid;
							} else {
								hi_k = mid;
							}
						}
						act = lo_k;
					}
					int64_t bu = INT64_MAX;
					if (b0.kf_n > 0) {
						if (kfs[act].v != 0) {
							bu = t0;
						} else {
							const int32_t p_act = kfs[act].p;
							for (uint32_t k = act + 1; k < b0.kf_n; ++k) {
								if (kfs[k].v != 0 || kfs[k].p != p_act) {
									bu = std::max(t0, kfs[k].t - 2);
									break;
								}
							}
						}
					} else {
						bu = t0;
					}
					bst.mv_cache_t0 = t0;
					bst.mv_static_until = bu;
				}
				rec.cls_moving = false;
				rec.cls_blk0 = bi;
				rec.cls_blk_ver = bst.mv_ver;
				rec.cls_valid_until = std::min(hist_until, bst.mv_static_until);
				out_moving = false;
				out_blk0 = rec.cls_blk0;
				out_blk_ver = rec.cls_blk_ver;
				out_valid_until = rec.cls_valid_until;
			};
			auto eval_mv_slot = [&](const GpuKind &gk, int s, int32_t ri, int8_t copy_idx, int64_t var,
					float *dst16, float &out_x, float &out_y, float &out_z, bool &out_hidden) {
				if (ri < 0 || size_t(ri) >= gpu_rec_st_.size()) {
					dst16[15] = 0.0f;
					out_hidden = true;
					return;
				}
				GpuMvPrimaryEval &rec = get_rec_eval(ri);
				if (!rec.eval_done) {
					rec.eval_done = true;
					const int s0 = copy_idx == 0 ? s : gpu_rec_st_[size_t(ri)].gpu_slots[0];
					if (s0 < 0 || gk.base + s0 < 0) {
						rec.valid = false;
						rec.hidden = true;
					} else {
						const GpuEvalOut ev0 = gpu_eval_slot(gk.base + s0, clk_rel, true);
						rec.valid = ev0.valid;
						rec.hidden = ev0.hidden;
						rec.x = ev0.x;
						rec.y0 = ev0.y;
						rec.z = ev0.z;
						rec.turn0 = ev0.turn;
						rec.jitter = ev0.jitter;
					}
				}
				if (!rec.valid || rec.hidden) {
					dst16[15] = 0.0f;
					out_hidden = true;
					return;
				}
				out_hidden = false;
				out_x = rec.x;
				out_z = rec.z;
				float y = rec.y0;
				float turn = rec.turn0;
				float copy_bit = 0.0f;
				if (copy_idx > 0) {
					const float *pc = &gpu_items_.data[size_t(gk.base + s) * beltn::FLOATS];
					const int copy_k = int(std::round(pc[1]));
					const float pile_step = pc[2];
					y = rec.y0 + pile_step * float(copy_k);
					turn = rec.turn0 + PILE_TURN * float(copy_k);
					copy_bit = copy_k > 0 ? 128.0f : 0.0f;
				}
				out_y = y;
				const float cs = std::cos(turn);
				const float sn = std::sin(turn);
				dst16[0] = cs;
				dst16[1] = 0.0f;
				dst16[2] = sn;
				dst16[3] = rec.x;
				dst16[4] = 0.0f;
				dst16[5] = 1.0f;
				dst16[6] = 0.0f;
				dst16[7] = y;
				dst16[8] = -sn;
				dst16[9] = 0.0f;
				dst16[10] = cs;
				dst16[11] = rec.z;
				dst16[12] = float(var) + copy_bit;
				dst16[13] = rec.jitter;
				dst16[14] = 0.0f;
				dst16[15] = SHOW_CLOCK;
			};

			std::vector<int> static_upd;
			for (auto &kv : gpu_kinds_) {
				const int64_t kkey = kv.first;
				GpuKind &gk = kv.second;
				gk.mv_key = kkey;
				const int band = kkey >= 0 ? int(kkey / BAND_STEP) : 0;
				if (band > mv_max_band || gk.top <= 0) {
					if (!gk.mv_full_recheck || gk.mv_active || !gk.mv_moving_slots.empty() || gk.mv_static_has || !gk.mv_blk_refs.empty()) {
						gpu_mv_clear_kind_watches(gk);
						gk.mv_blk_dirty = false;
						gk.mv_full_recheck = true;
						gk.mv_moving_slots.clear();
						gk.mv_next_wake_t0 = INT64_MAX;
						gk.mv_prev_t0 = INT64_MIN;
						gk.mv_static_has = false;
						if (!gk.mv_states.empty()) {
							std::fill(gk.mv_states.begin(), gk.mv_states.end(), GpuKind::MvSlotState());
						}
					}
					if (gk.mv_active) {
						gpu_mv_clear_kind_buf(gk, true);
						GpuMvDelta md;
						md.key = kkey;
						md.n = -1;
						out.mv_kinds.push_back(md);
					}
					continue;
				}
				if (gk.mv_uid_active != use_mv_uid && (gk.mv_active || gk.mv_uid_active)) {
					gpu_mv_uid_reset(gk);
					gk.mv_prev_buf.clear();
					gk.mv_prev_is_custom = false;
					gk.mv_last_chg = false;
					gk.mv_layout_dirty = true;
					gk.mv_hash_ok = false;
				}
				if (gk.mv_states.size() < size_t(gk.cap)) {
					gk.mv_states.resize(size_t(gk.cap));
					gk.mv_mats.resize(size_t(gk.cap) * 16, 0.0f);
					gk.mv_pos.resize(size_t(gk.cap) * 3, 0.0f);
					gk.mv_out_idx.resize(size_t(gk.cap), -1);
					gk.mv_full_recheck = true;
					gk.mv_layout_dirty = true;
				}
				const int64_t var = kkey >= 0 ? ((kkey % BAND_STEP) / VARIANT_STEP) : 0;
				const bool t0_changed = (t0 != gk.mv_prev_t0);
				static_upd.clear();
				const bool did_scan = (gk.mv_full_recheck || gk.mv_blk_dirty || t0 >= gk.mv_next_wake_t0);
				bool dirty_slots_ran = false;
				if (did_scan) {
					mv_kind_scans_delta++;
					gk.mv_blk_dirty = false;
					gk.mv_static_bounds_dirty = false;
					for (int32_t ds : gk.mv_dirty_slots) {
						if (ds >= 0 && size_t(ds) < gk.mv_states.size()) {
							gk.mv_states[size_t(ds)].dirty_queued = 0;
						}
					}
					gk.mv_dirty_slots.clear();
					gk.mv_moving_slots.clear();
					gk.mv_next_wake_t0 = INT64_MAX;
					gk.mv_static_has = false;
					for (int s = 0; s < gk.top; ++s) {
						const GpuSlotOwner &ow = gk.owners[size_t(s)];
						GpuKind::MvSlotState &ms = gk.mv_states[size_t(s)];
						ms.dirty_queued = 0;
						if (ow.rec < 0 || size_t(ow.rec) >= gpu_rec_st_.size()) {
							gpu_mv_set_slot_blk_watch(gk, s, -1);
							ms = GpuKind::MvSlotState();
							continue;
						}
						const bool static_ok = (ms.state == 1 || ms.state == 2) &&
								t0 <= ms.valid_until_t0 &&
								(ms.blk0 < 0 || (size_t(ms.blk0) < gpu_blk_st_.size() && gpu_blk_st_[size_t(ms.blk0)].mv_ver == ms.blk_mv_ver));
						if (static_ok) {
							if (ms.valid_until_t0 < INT64_MAX) {
								gk.mv_next_wake_t0 = std::min(gk.mv_next_wake_t0, ms.valid_until_t0 + 1);
							}
							if (ms.state == 2) {
								const float sx = gk.mv_pos[size_t(s) * 3 + 0];
								const float sy = gk.mv_pos[size_t(s) * 3 + 1];
								const float sz = gk.mv_pos[size_t(s) * 3 + 2];
								if (!gk.mv_static_has) {
									gk.mv_static_lo = gk.mv_static_hi = Vector3(sx, sy, sz);
									gk.mv_static_has = true;
								} else {
									gk.mv_static_lo = Vector3(std::min(gk.mv_static_lo.x, sx), std::min(gk.mv_static_lo.y, sy), std::min(gk.mv_static_lo.z, sz));
									gk.mv_static_hi = Vector3(std::max(gk.mv_static_hi.x, sx), std::max(gk.mv_static_hi.y, sy), std::max(gk.mv_static_hi.z, sz));
								}
							}
							continue;
						}
						const uint8_t prev_state = ms.state;
						const bool prev_shown = (size_t(s) < gk.mv_out_idx.size() && gk.mv_out_idx[size_t(s)] >= 0);
						mv_slot_evals_delta++;
						bool is_mv = false;
						int32_t blk0 = -1;
						uint32_t blk_ver = 0;
						int64_t v_until = INT64_MAX;
						classify_primary(ow.rec, is_mv, blk0, blk_ver, v_until);
						gpu_mv_set_slot_blk_watch(gk, s, blk0);
						if (is_mv) {
							ms.state = 3;
							ms.blk0 = blk0;
							ms.blk_mv_ver = blk_ver;
							ms.valid_until_t0 = v_until;
							ms.moving_pos = int32_t(gk.mv_moving_slots.size());
							gk.mv_moving_slots.push_back(s);
						} else {
							float sx = 0.0f, sy = 0.0f, sz = 0.0f;
							bool hidden = true;
							float tmp16[STRIDE];
							eval_mv_slot(gk, s, ow.rec, ow.copy, var, tmp16, sx, sy, sz, hidden);
							float *dst16 = &gk.mv_mats[size_t(s) * STRIDE];
							const bool mat_diff = (prev_state == 0 || std::memcmp(dst16, tmp16, sizeof(tmp16)) != 0);
							if (mat_diff) {
								std::memcpy(dst16, tmp16, sizeof(tmp16));
							}
							gk.mv_pos[size_t(s) * 3 + 0] = sx;
							gk.mv_pos[size_t(s) * 3 + 1] = sy;
							gk.mv_pos[size_t(s) * 3 + 2] = sz;
							ms.state = hidden ? 1 : 2;
							ms.blk0 = blk0;
							ms.blk_mv_ver = blk_ver;
							ms.valid_until_t0 = v_until;
							ms.moving_pos = -1;
							if (v_until < INT64_MAX) {
								gk.mv_next_wake_t0 = std::min(gk.mv_next_wake_t0, v_until + 1);
							}
							if (!hidden) {
								if (!gk.mv_static_has) {
									gk.mv_static_lo = gk.mv_static_hi = Vector3(sx, sy, sz);
									gk.mv_static_has = true;
								} else {
									gk.mv_static_lo = Vector3(std::min(gk.mv_static_lo.x, sx), std::min(gk.mv_static_lo.y, sy), std::min(gk.mv_static_lo.z, sz));
									gk.mv_static_hi = Vector3(std::max(gk.mv_static_hi.x, sx), std::max(gk.mv_static_hi.y, sy), std::max(gk.mv_static_hi.z, sz));
								}
							}
							const bool now_shown = !hidden;
							if (prev_shown != now_shown) {
								gk.mv_layout_dirty = true;
							} else if (now_shown && gk.mv_active && !gk.mv_layout_dirty && mat_diff) {
								static_upd.push_back(s);
							}
						}
					}
					gk.mv_full_recheck = false;
				} else {
					bool static_bounds_dirty = gk.mv_static_bounds_dirty;
					gk.mv_static_bounds_dirty = false;
					if (!gk.mv_dirty_slots.empty()) {
						dirty_slots_ran = true;
						for (int32_t ds : gk.mv_dirty_slots) {
							if (ds < 0 || size_t(ds) >= gk.mv_states.size() || size_t(ds) >= gk.owners.size()) {
								continue;
							}
							GpuKind::MvSlotState &ms = gk.mv_states[size_t(ds)];
							ms.dirty_queued = 0;
							if (ms.state == 2) {
								static_bounds_dirty = true;
							}
							if (ds >= gk.top || gk.owners[size_t(ds)].rec < 0 || size_t(gk.owners[size_t(ds)].rec) >= gpu_rec_st_.size()) {
								if (size_t(ds) < gk.mv_out_idx.size() && gk.mv_out_idx[size_t(ds)] >= 0) {
									gk.mv_layout_dirty = true;
								}
								ms = GpuKind::MvSlotState();
								continue;
							}
							const GpuSlotOwner &ow = gk.owners[size_t(ds)];
							const uint8_t prev_state = ms.state;
							const bool prev_shown = (size_t(ds) < gk.mv_out_idx.size() && gk.mv_out_idx[size_t(ds)] >= 0);
							mv_slot_evals_delta++;
							bool is_mv = false;
							int32_t blk0 = -1;
							uint32_t blk_ver = 0;
							int64_t v_until = INT64_MAX;
							classify_primary(ow.rec, is_mv, blk0, blk_ver, v_until);
							gpu_mv_set_slot_blk_watch(gk, ds, blk0);
							if (is_mv) {
								if (prev_state != 3 || ms.moving_pos < 0 || size_t(ms.moving_pos) >= gk.mv_moving_slots.size() ||
										gk.mv_moving_slots[size_t(ms.moving_pos)] != ds) {
									ms.moving_pos = int32_t(gk.mv_moving_slots.size());
									gk.mv_moving_slots.push_back(ds);
								}
								ms.state = 3;
								ms.blk0 = blk0;
								ms.blk_mv_ver = blk_ver;
								ms.valid_until_t0 = v_until;
								if (!prev_shown) {
									gk.mv_layout_dirty = true;
								}
							} else {
								float sx = 0.0f, sy = 0.0f, sz = 0.0f;
								bool hidden = true;
								float tmp16[STRIDE];
								eval_mv_slot(gk, ds, ow.rec, ow.copy, var, tmp16, sx, sy, sz, hidden);
								float *dst16 = &gk.mv_mats[size_t(ds) * STRIDE];
								const bool mat_diff = (prev_state == 0 || std::memcmp(dst16, tmp16, sizeof(tmp16)) != 0);
								if (mat_diff) {
									std::memcpy(dst16, tmp16, sizeof(tmp16));
								}
								gk.mv_pos[size_t(ds) * 3 + 0] = sx;
								gk.mv_pos[size_t(ds) * 3 + 1] = sy;
								gk.mv_pos[size_t(ds) * 3 + 2] = sz;
								ms.state = hidden ? 1 : 2;
								ms.blk0 = blk0;
								ms.blk_mv_ver = blk_ver;
								ms.valid_until_t0 = v_until;
								ms.moving_pos = -1;
								if (v_until < INT64_MAX) {
									gk.mv_next_wake_t0 = std::min(gk.mv_next_wake_t0, v_until + 1);
								}
								if (!hidden && !static_bounds_dirty) {
									if (!gk.mv_static_has) {
										gk.mv_static_lo = gk.mv_static_hi = Vector3(sx, sy, sz);
										gk.mv_static_has = true;
									} else {
										gk.mv_static_lo = Vector3(std::min(gk.mv_static_lo.x, sx), std::min(gk.mv_static_lo.y, sy), std::min(gk.mv_static_lo.z, sz));
										gk.mv_static_hi = Vector3(std::max(gk.mv_static_hi.x, sx), std::max(gk.mv_static_hi.y, sy), std::max(gk.mv_static_hi.z, sz));
									}
								}
								const bool now_shown = !hidden;
								if (prev_shown != now_shown) {
									gk.mv_layout_dirty = true;
								} else if (now_shown && gk.mv_active && !gk.mv_layout_dirty && mat_diff) {
									static_upd.push_back(ds);
								}
							}
						}
						gk.mv_dirty_slots.clear();
					}
					if (static_bounds_dirty) {
						dirty_slots_ran = true;
						gk.mv_static_has = false;
						for (int rs = 0; rs < gk.top; ++rs) {
							if (size_t(rs) < gk.mv_states.size() && gk.mv_states[size_t(rs)].state == 2) {
								const float sx = gk.mv_pos[size_t(rs) * 3 + 0];
								const float sy = gk.mv_pos[size_t(rs) * 3 + 1];
								const float sz = gk.mv_pos[size_t(rs) * 3 + 2];
								if (!gk.mv_static_has) {
									gk.mv_static_lo = gk.mv_static_hi = Vector3(sx, sy, sz);
									gk.mv_static_has = true;
								} else {
									gk.mv_static_lo = Vector3(std::min(gk.mv_static_lo.x, sx), std::min(gk.mv_static_lo.y, sy), std::min(gk.mv_static_lo.z, sz));
									gk.mv_static_hi = Vector3(std::max(gk.mv_static_hi.x, sx), std::max(gk.mv_static_hi.y, sy), std::max(gk.mv_static_hi.z, sz));
								}
							}
						}
					}
					if (t0_changed && !gk.mv_moving_slots.empty()) {
					for (size_t i = gk.mv_moving_slots.size(); i-- > 0;) {
						const int s = gk.mv_moving_slots[i];
						if (s < 0 || size_t(s) >= gk.owners.size()) {
							const int last_s = gk.mv_moving_slots.back();
							gk.mv_moving_slots[i] = last_s;
							if (last_s >= 0 && size_t(last_s) < gk.mv_states.size()) {
								gk.mv_states[size_t(last_s)].moving_pos = int32_t(i);
							}
							gk.mv_moving_slots.pop_back();
							gk.mv_layout_dirty = true;
							continue;
						}
						const GpuSlotOwner &ow = gk.owners[size_t(s)];
						if (ow.rec < 0 || size_t(ow.rec) >= gpu_rec_st_.size()) {
							gpu_mv_set_slot_blk_watch(gk, s, -1);
							gk.mv_states[size_t(s)] = GpuKind::MvSlotState();
							const int last_s = gk.mv_moving_slots.back();
							gk.mv_moving_slots[i] = last_s;
							if (last_s >= 0 && size_t(last_s) < gk.mv_states.size()) {
								gk.mv_states[size_t(last_s)].moving_pos = int32_t(i);
							}
							gk.mv_moving_slots.pop_back();
							gk.mv_layout_dirty = true;
							continue;
						}
						bool is_mv = false;
						int32_t blk0 = -1;
						uint32_t blk_ver = 0;
						int64_t v_until = INT64_MAX;
						classify_primary(ow.rec, is_mv, blk0, blk_ver, v_until);
						gpu_mv_set_slot_blk_watch(gk, s, blk0);
						if (!is_mv) {
							GpuKind::MvSlotState &ms = gk.mv_states[size_t(s)];
							const bool prev_shown = (size_t(s) < gk.mv_out_idx.size() && gk.mv_out_idx[size_t(s)] >= 0);
							float sx = 0.0f, sy = 0.0f, sz = 0.0f;
							bool hidden = true;
							float tmp16[STRIDE];
							eval_mv_slot(gk, s, ow.rec, ow.copy, var, tmp16, sx, sy, sz, hidden);
							float *dst16 = &gk.mv_mats[size_t(s) * STRIDE];
							const bool mat_diff = std::memcmp(dst16, tmp16, sizeof(tmp16)) != 0;
							if (mat_diff) {
								std::memcpy(dst16, tmp16, sizeof(tmp16));
							}
							gk.mv_pos[size_t(s) * 3 + 0] = sx;
							gk.mv_pos[size_t(s) * 3 + 1] = sy;
							gk.mv_pos[size_t(s) * 3 + 2] = sz;
							ms.state = hidden ? 1 : 2;
							ms.blk_mv_ver = blk_ver;
							ms.valid_until_t0 = v_until;
							ms.moving_pos = -1;
							if (v_until < INT64_MAX) {
								gk.mv_next_wake_t0 = std::min(gk.mv_next_wake_t0, v_until + 1);
							}
							if (!hidden) {
								if (!gk.mv_static_has) {
									gk.mv_static_lo = gk.mv_static_hi = Vector3(sx, sy, sz);
									gk.mv_static_has = true;
								} else {
									gk.mv_static_lo = Vector3(std::min(gk.mv_static_lo.x, sx), std::min(gk.mv_static_lo.y, sy), std::min(gk.mv_static_lo.z, sz));
									gk.mv_static_hi = Vector3(std::max(gk.mv_static_hi.x, sx), std::max(gk.mv_static_hi.y, sy), std::max(gk.mv_static_hi.z, sz));
								}
							}
							const int last_s = gk.mv_moving_slots.back();
							gk.mv_moving_slots[i] = last_s;
							gk.mv_states[size_t(last_s)].moving_pos = int32_t(i);
							gk.mv_moving_slots.pop_back();
							const bool now_shown = !hidden;
							if (prev_shown != now_shown) {
								gk.mv_layout_dirty = true;
							} else if (now_shown && gk.mv_active && !gk.mv_layout_dirty && mat_diff) {
								static_upd.push_back(s);
							}
						}
					}
				}
				}
				gk.mv_prev_t0 = t0;

				if (gk.mv_moving_slots.empty()) {
					if (gk.mv_active) {
						gpu_mv_clear_kind_buf(gk, true);
						GpuMvDelta md;
						md.key = kkey;
						md.n = -1;
						out.mv_kinds.push_back(md);
					}
					continue;
				}

				if (!gk.mv_layout_dirty && gk.mv_active && static_upd.empty() && !t0_changed && !did_scan && !dirty_slots_ran && clk_rel == gk.mv_prev_clk_rel) {
					GpuMvDelta md;
					md.key = kkey;
					md.n = gk.mv_n;
					md.cap = gk.mv_cap;
					md.chg = 0;
					md.bounds = gk.mv_bounds;
					md.buf = gk.mv_buf[gk.mv_buf_presented & 1u];
					out.mv_kinds.push_back(md);
					continue;
				}

				bool has_mv_box = false;
				Vector3 mv_lo, mv_hi;
				for (int s : gk.mv_moving_slots) {
					if (s < 0 || size_t(s) >= gk.owners.size() || size_t(s) >= gk.mv_out_idx.size()) {
						gk.mv_layout_dirty = true;
						continue;
					}
					const GpuSlotOwner &ow = gk.owners[size_t(s)];
					float mx = 0.0f, my = 0.0f, mz = 0.0f;
					bool hidden = true;
					eval_mv_slot(gk, s, ow.rec, ow.copy, var, &gk.mv_mats[size_t(s) * STRIDE], mx, my, mz, hidden);
					gk.mv_pos[size_t(s) * 3 + 0] = mx;
					gk.mv_pos[size_t(s) * 3 + 1] = my;
					gk.mv_pos[size_t(s) * 3 + 2] = mz;
					const bool was_hidden = gk.mv_out_idx[size_t(s)] < 0;
					if (hidden != was_hidden) {
						gk.mv_layout_dirty = true;
					}
					if (!hidden) {
						if (!has_mv_box) {
							mv_lo = mv_hi = Vector3(mx, my, mz);
							has_mv_box = true;
						} else {
							mv_lo = Vector3(std::min(mv_lo.x, mx), std::min(mv_lo.y, my), std::min(mv_lo.z, mz));
							mv_hi = Vector3(std::max(mv_hi.x, mx), std::max(mv_hi.y, my), std::max(mv_hi.z, mz));
						}
					}
				}

				const bool was_active = gk.mv_active;
				const int prev_n = gk.mv_n;
				int n = 0;
				int cap = 0;
				uint64_t xor_h = gk.mv_hash_ok ? gk.mv_hash : 0ULL;
				bool any_diff = false;
				const uint8_t front = gk.mv_buf_presented & 1u;
				const uint8_t back = front ^ 1u;
				if (gk.mv_layout_dirty || !gk.mv_active) {
					tmp.clear();
					tmp.reserve(size_t(use_mv_uid ? std::max(gk.top, gk.mv_oi_top) : gk.top) * STRIDE);
					if (use_mv_uid) {
						gk.mv_uid_active = true;
						for (int s = 0; s < gk.top; ++s) {
							const uint8_t st_code = gk.mv_states[size_t(s)].state;
							bool shown = false;
							const float *mp = &gk.mv_mats[size_t(s) * STRIDE];
							if (st_code == 2) {
								shown = true;
							} else if (st_code == 3) {
								// eval_mv_slot sets dst16[15] = hidden ? 0.0f : SHOW_CLOCK.
								shown = (mp[15] == SHOW_CLOCK);
							}
							if (!shown) {
								gpu_mv_uid_release_slot(gk, s);
								continue;
							}
							const int32_t oi = gpu_mv_uid_alloc_oi(gk, s);
							if (size_t(oi + 1) * STRIDE > tmp.size()) {
								tmp.resize(size_t(oi + 1) * STRIDE);
							}
							std::memcpy(tmp.data() + size_t(oi) * STRIDE, mp, sizeof(float) * STRIDE);
						}
						n = gk.mv_oi_top;
						if (size_t(n) * STRIDE > tmp.size()) {
							tmp.resize(size_t(n) * STRIDE);
						}
						xor_h = 0ULL;
						for (int32_t oi = 0; oi < n; ++oi) {
							float *p = tmp.data() + size_t(oi) * STRIDE;
							const uint8_t st_oi = (size_t(oi) < gk.mv_oi_state.size()) ? gk.mv_oi_state[size_t(oi)] : 0;
							if (st_oi != 1 && st_oi != 4) {
								gpu_mv_write_tombstone(p);
							}
							xor_h ^= hash_mv_slot(oi, p);
						}
					} else {
						xor_h = 0ULL;
						for (int s = 0; s < gk.top; ++s) {
							const uint8_t st_code = gk.mv_states[size_t(s)].state;
							bool shown = false;
							const float *mp = &gk.mv_mats[size_t(s) * STRIDE];
							if (st_code == 2) {
								shown = true;
							} else if (st_code == 3) {
								// eval_mv_slot sets dst16[15] = hidden ? 0.0f : SHOW_CLOCK.
								shown = (mp[15] == SHOW_CLOCK);
							}
							if (!shown) {
								gk.mv_out_idx[size_t(s)] = -1;
								continue;
							}
							gk.mv_out_idx[size_t(s)] = n;
							xor_h ^= hash_mv_slot(n, mp);
							const size_t at = tmp.size();
							tmp.resize(at + STRIDE);
							std::memcpy(tmp.data() + at, mp, sizeof(float) * STRIDE);
							n++;
						}
					}
					cap = n == 0 ? 0 : ((n + 255) / 256) * 256;
					gk.mv_layout_gen++;
					if (gk.mv_buf[back].size() != int64_t(cap) * STRIDE) {
						gk.mv_buf[back].resize(int64_t(cap) * STRIDE);
					}
					if (cap > 0) {
						float *w = gk.mv_buf[back].ptrw();
						if (!tmp.empty()) {
							std::memcpy(w, tmp.data(), sizeof(float) * tmp.size());
						}
						const size_t rem = size_t(cap) * STRIDE - tmp.size();
						if (rem > 0) {
							std::memset(w + tmp.size(), 0, sizeof(float) * rem);
						}
					}
					gk.mv_buf_gen[back] = gk.mv_layout_gen;
					gk.mv_prev_written_slots.clear();
					any_diff = (!gk.mv_hash_ok || xor_h != gk.mv_hash || gk.mv_n != n);
					if (use_mv_uid) {
						if (any_diff && (!was_active || !gk.mv_new_oi_pend.empty() || !gk.mv_free_oi_pend.empty() || prev_n != n)) {
							gpu_mv_uid_build_prev(gk, gk.mv_buf[back].ptr(), n, cap, gk.mv_buf[front], prev_n, was_active);
						} else {
							gk.mv_prev_is_custom = false;
						}
						gpu_mv_uid_promote_and_trim(gk);
						gk.mv_layout_dirty = (gk.mv_oi_top != n);
					} else {
						gk.mv_prev_is_custom = false;
						gk.mv_layout_dirty = false;
					}
					gk.mv_buf_presented = back;
				} else {
					gk.mv_prev_is_custom = false;
					n = gk.mv_n;
					cap = gk.mv_cap;
					if (cap > 0) {
						const float *r = gk.mv_buf[front].ptr();
						const int64_t f_floats = gk.mv_buf[front].size();
						auto check_slot_diff = [&](int s) {
							if (s < 0 || size_t(s) >= gk.mv_out_idx.size()) {
								return;
							}
							const int32_t oi = gk.mv_out_idx[size_t(s)];
							if (oi >= 0 && int64_t(oi + 1) * STRIDE <= f_floats) {
								const float *dst = r + size_t(oi) * STRIDE;
								const float *src = &gk.mv_mats[size_t(s) * STRIDE];
								if (std::memcmp(dst, src, sizeof(float) * STRIDE) != 0) {
									if (gk.mv_hash_ok) {
										xor_h ^= hash_mv_slot(oi, dst) ^ hash_mv_slot(oi, src);
									}
									any_diff = true;
								}
							}
						};
						for (int s : static_upd) {
							check_slot_diff(s);
						}
						for (int s : gk.mv_moving_slots) {
							check_slot_diff(s);
						}
						if (!gk.mv_hash_ok || any_diff) {
							if (gk.mv_buf[back].size() != int64_t(cap) * STRIDE) {
								gk.mv_buf[back].resize(int64_t(cap) * STRIDE);
							}
							float *w = gk.mv_buf[back].ptrw();
							const int64_t b_floats = gk.mv_buf[back].size();
							if (gk.mv_buf_gen[back] != gk.mv_layout_gen) {
								if (f_floats == b_floats) {
									std::memcpy(w, r, sizeof(float) * size_t(b_floats));
								} else {
									std::memset(w, 0, sizeof(float) * size_t(b_floats));
								}
								gk.mv_buf_gen[back] = gk.mv_layout_gen;
							} else {
								for (int prev_s : gk.mv_prev_written_slots) {
									if (prev_s >= 0 && size_t(prev_s) < gk.mv_out_idx.size()) {
										const int32_t oi = gk.mv_out_idx[size_t(prev_s)];
										if (oi >= 0 && int64_t(oi + 1) * STRIDE <= b_floats &&
												size_t(prev_s + 1) * STRIDE <= gk.mv_mats.size()) {
											std::memcpy(w + size_t(oi) * STRIDE,
													&gk.mv_mats[size_t(prev_s) * STRIDE],
													sizeof(float) * STRIDE);
										}
									}
								}
							}
							gk.mv_prev_written_slots.clear();
							auto write_back_slot = [&](int s) {
								if (s < 0 || size_t(s) >= gk.mv_out_idx.size()) {
									return;
								}
								const int32_t oi = gk.mv_out_idx[size_t(s)];
								if (oi >= 0 && int64_t(oi + 1) * STRIDE <= b_floats) {
									float *dst = w + size_t(oi) * STRIDE;
									const float *src = &gk.mv_mats[size_t(s) * STRIDE];
									if (std::memcmp(dst, src, sizeof(float) * STRIDE) != 0) {
										std::memcpy(dst, src, sizeof(float) * STRIDE);
									}
									gk.mv_prev_written_slots.push_back(s);
								}
							};
							for (int s : static_upd) {
								write_back_slot(s);
							}
							for (int s : gk.mv_moving_slots) {
								write_back_slot(s);
							}
							if (!gk.mv_hash_ok) {
								xor_h = 0ULL;
								for (int oi = 0; oi < n; ++oi) {
									xor_h ^= hash_mv_slot(oi, w + size_t(oi) * STRIDE);
								}
								any_diff = true;
							}
							gk.mv_buf_presented = back;
						}
					}
				}

				if (cap > 0 && (gk.mv_static_has || has_mv_box)) {
					Vector3 lo = gk.mv_static_has ? gk.mv_static_lo : mv_lo;
					Vector3 hi = gk.mv_static_has ? gk.mv_static_hi : mv_hi;
					if (gk.mv_static_has && has_mv_box) {
						lo = Vector3(std::min(lo.x, mv_lo.x), std::min(lo.y, mv_lo.y), std::min(lo.z, mv_lo.z));
						hi = Vector3(std::max(hi.x, mv_hi.x), std::max(hi.y, mv_hi.y), std::max(hi.z, mv_hi.z));
					}
					gk.mv_bounds = AABB(lo, hi - lo).grow(1.0);
				} else {
					gk.mv_bounds = AABB();
				}
				gk.mv_n = n;
				gk.mv_cap = cap;
				gk.mv_prev_clk_rel = clk_rel;
				const int chg = (gk.mv_hash_ok && !any_diff && gk.mv_sent_n == n && gk.mv_bounds_sent == gk.mv_bounds) ? 0 : 1;
				gk.mv_last_chg = (chg != 0);
				gk.mv_hash = xor_h;
				gk.mv_hash_ok = true;
				gk.mv_sent_n = n;
				gk.mv_bounds_sent = gk.mv_bounds;
				gk.mv_active = true;
				GpuMvDelta md;
				md.key = kkey;
				md.n = n;
				md.cap = cap;
				md.chg = chg;
				md.bounds = gk.mv_bounds;
				md.buf = gk.mv_buf[gk.mv_buf_presented & 1u];
				out.mv_kinds.push_back(md);
			}
		} else {
			for (auto &kv : gpu_kinds_) {
			const int64_t kkey = kv.first;
			GpuKind &gk = kv.second;
			const int band = kkey >= 0 ? int(kkey / BAND_STEP) : 0;
			if (band > mv_max_band || gk.top <= 0) {
				if (gk.mv_active) {
					gpu_mv_clear_kind_buf(gk, true);
					GpuMvDelta md;
					md.key = kkey;
					md.n = -1;
					out.mv_kinds.push_back(md);
				}
				continue;
			}
			bool moving = false;
			for (int s = 0; s < gk.top; ++s) {
				const GpuSlotOwner &ow = gk.owners[size_t(s)];
				if (ow.rec < 0 || ow.copy != 0 || size_t(ow.rec) >= gpu_rec_st_.size()) {
					continue;
				}
				const GpuRecSt &st = gpu_rec_st_[size_t(ow.rec)];
				if (!st.in_live) {
					continue;
				}
				if (st.smooth_active) {
					moving = true;
					break;
				}
				if (size_t(ow.rec) >= gpu_prev_rec_stamp_.size() || gpu_prev_rec_stamp_[size_t(ow.rec)] != gpu_prev_pos_stamp_) {
					continue;
				}
				const int32_t si = gpu_prev_rec_pos_[size_t(ow.rec)];
				if (si < 0 || size_t(si) >= snap->items.size()) {
					continue;
				}
				const SnapItem &it = snap->items[size_t(si)];
				const Entry *e0 = entry_at_snap_item(*snap, it, t0);
				if (!e0 || e0->blk < 0 || size_t(e0->blk) >= snap->blocks.size()) {
					continue;
				}
				const SnapBlock &b0 = snap->blocks[size_t(e0->blk)];
				if (b0.line < 0 || size_t(b0.line) >= snap_drawn_.size() || !snap_drawn_[size_t(b0.line)]) {
					continue;
				}
				if (size_t(e0->blk) < gpu_blk_st_.size() && gpu_blk_st_[size_t(e0->blk)].smooth_active) {
					moving = true;
					break;
				}
				const Entry *e1 = entry_at_snap_item(*snap, it, t0 + 1);
				if (!e1 || e1->blk != e0->blk || e1->off != e0->off ||
						place_at_snap(*snap, b0, t0) != place_at_snap(*snap, b0, t0 + 1)) {
					moving = true;
					break;
				}
			}
			if (!moving) {
				if (gk.mv_active) {
					gpu_mv_clear_kind_buf(gk, true);
					GpuMvDelta md;
					md.key = kkey;
					md.n = -1;
					out.mv_kinds.push_back(md);
				}
				continue;
			}
			if (gk.mv_uid_active != use_mv_uid && (gk.mv_active || gk.mv_uid_active)) {
				gpu_mv_uid_reset(gk);
				gk.mv_prev_buf.clear();
				gk.mv_prev_is_custom = false;
				gk.mv_last_chg = false;
				gk.mv_hash_ok = false;
			}
			const bool was_active = gk.mv_active;
			const int prev_n = gk.mv_n;
			if (use_mv_uid) {
				if (gk.mv_out_idx.size() < size_t(gk.cap)) {
					gk.mv_out_idx.resize(size_t(gk.cap), -1);
				}
				gk.mv_uid_active = true;
			}
			const int64_t var = kkey >= 0 ? ((kkey % BAND_STEP) / VARIANT_STEP) : 0;
			tmp.clear();
			tmp.reserve(size_t(use_mv_uid ? std::max(gk.top, gk.mv_oi_top) : gk.top) * STRIDE);
			int n = 0;
			bool has_box = false;
			Vector3 lo, hi;
			for (int s = 0; s < gk.top; ++s) {
				if (gk.owners[size_t(s)].rec < 0) {
					if (use_mv_uid) {
						gpu_mv_uid_release_slot(gk, s);
					}
					continue;
				}
				const GpuEvalOut ev = gpu_eval_slot(gk.base + s, clk_rel, true);
				if (!ev.valid || ev.hidden) {
					if (use_mv_uid) {
						gpu_mv_uid_release_slot(gk, s);
					}
					continue;
				}
				float *o = nullptr;
				if (use_mv_uid) {
					const int32_t oi = gpu_mv_uid_alloc_oi(gk, s);
					if (size_t(oi + 1) * STRIDE > tmp.size()) {
						tmp.resize(size_t(oi + 1) * STRIDE);
					}
					o = tmp.data() + size_t(oi) * STRIDE;
				} else {
					const size_t at = tmp.size();
					tmp.resize(at + STRIDE);
					o = tmp.data() + at;
					n++;
				}
				const float cs = std::cos(ev.turn);
				const float sn = std::sin(ev.turn);
				o[0] = cs;
				o[1] = 0.0f;
				o[2] = sn;
				o[3] = ev.x;
				o[4] = 0.0f;
				o[5] = 1.0f;
				o[6] = 0.0f;
				o[7] = ev.y;
				o[8] = -sn;
				o[9] = 0.0f;
				o[10] = cs;
				o[11] = ev.z;
				o[12] = float(var) + (ev.copy_k > 0 ? 128.0f : 0.0f);
				o[13] = ev.jitter;
				o[14] = 0.0f;
				o[15] = SHOW_CLOCK;
				if (!has_box) {
					lo = hi = Vector3(ev.x, ev.y, ev.z);
					has_box = true;
				} else {
					lo = Vector3(std::min(lo.x, ev.x), std::min(lo.y, ev.y), std::min(lo.z, ev.z));
					hi = Vector3(std::max(hi.x, ev.x), std::max(hi.y, ev.y), std::max(hi.z, ev.z));
				}
			}
			if (use_mv_uid) {
				n = gk.mv_oi_top;
				if (size_t(n) * STRIDE > tmp.size()) {
					tmp.resize(size_t(n) * STRIDE);
				}
				for (int32_t oi = 0; oi < n; ++oi) {
					const uint8_t st_oi = (size_t(oi) < gk.mv_oi_state.size()) ? gk.mv_oi_state[size_t(oi)] : 0;
					if (st_oi != 1 && st_oi != 4) {
						gpu_mv_write_tombstone(tmp.data() + size_t(oi) * STRIDE);
					}
				}
			}
			const int cap = n == 0 ? 0 : ((n + 255) / 256) * 256;
			const uint8_t front = gk.mv_buf_presented & 1u;
			const uint8_t back = front ^ 1u;
			gk.mv_layout_gen++;
			if (gk.mv_buf[back].size() != int64_t(cap) * STRIDE) {
				gk.mv_buf[back].resize(int64_t(cap) * STRIDE);
			}
			if (cap > 0) {
				float *w = gk.mv_buf[back].ptrw();
				if (!tmp.empty()) {
					std::memcpy(w, tmp.data(), sizeof(float) * tmp.size());
				}
				const size_t rem = size_t(cap) * STRIDE - tmp.size();
				if (rem > 0) {
					std::memset(w + tmp.size(), 0, sizeof(float) * rem);
				}
				gk.mv_bounds = has_box ? AABB(lo, hi - lo).grow(1.0) : AABB();
			} else {
				gk.mv_bounds = AABB();
			}
			gk.mv_buf_gen[back] = gk.mv_layout_gen;
			gk.mv_prev_written_slots.clear();
			const uint64_t hsh = hash_f32_buf(gk.mv_buf[back]);
			const int chg = (gk.mv_hash_ok && hsh == gk.mv_hash && gk.mv_sent_n == n && gk.mv_bounds_sent == gk.mv_bounds) ? 0 : 1;
			if (use_mv_uid) {
				if (chg != 0 && (!was_active || !gk.mv_new_oi_pend.empty() || !gk.mv_free_oi_pend.empty() || prev_n != n)) {
					gpu_mv_uid_build_prev(gk, gk.mv_buf[back].ptr(), n, cap, gk.mv_buf[front], prev_n, was_active);
				} else {
					gk.mv_prev_is_custom = false;
				}
				gpu_mv_uid_promote_and_trim(gk);
			} else {
				gk.mv_prev_is_custom = false;
			}
			gk.mv_n = n;
			gk.mv_cap = cap;
			gk.mv_hash = hsh;
			gk.mv_hash_ok = true;
			gk.mv_sent_n = n;
			gk.mv_bounds_sent = gk.mv_bounds;
			gk.mv_active = true;
			gk.mv_last_chg = (chg != 0);
			if (chg != 0) {
				gk.mv_buf_presented = back;
			}
			GpuMvDelta md;
			md.key = kkey;
			md.n = n;
			md.cap = cap;
			md.chg = chg;
			md.bounds = gk.mv_bounds;
			md.buf = gk.mv_buf[gk.mv_buf_presented & 1u];
			out.mv_kinds.push_back(md);
		}
		}
	} else {
		gpu_mv_dirty_all_ = true;
		for (auto &kv : gpu_kinds_) {
			if (kv.second.mv_active) {
				gpu_mv_clear_kind_buf(kv.second, true);
			}
		}
	}
	for (auto it = gpu_kinds_.begin(); it != gpu_kinds_.end();) {
		const GpuKind &gk = it->second;
		if (gk.used <= 0 && gk.top <= 0 && gk.cap <= 0 && gk.sent_top <= 0 && !gk.mv_active && gk.mv_blk_refs.empty()) {
			it = gpu_kinds_.erase(it);
		} else {
			++it;
		}
	}

	std::shared_ptr<TruthTblDelta> truth_delta;
	if (gpu_presented_truth_.load(std::memory_order_acquire) &&
			gpu_presented_truth_armed_.load(std::memory_order_acquire)) {
		const int64_t cur_relayouts = gpu_items_.relayouts + gpu_blocks_.relayouts;
		const bool need_truth_full = !gpu_truth_tbl_seeded_ || rebased ||
				(gpu_truth_tbl_reset_gen_ != gpu_reset_gen_) ||
				(cur_relayouts != gpu_truth_tbl_relayouts_);
		const bool all_items = need_truth_full || gpu_items_.all_dirty || (gpu_items_.pages != gpu_truth_tbl_items_pages_);
		const bool all_blocks = need_truth_full || gpu_blocks_.all_dirty || (gpu_blocks_.pages != gpu_truth_tbl_blocks_pages_);
		truth_delta = std::make_shared<TruthTblDelta>();
		truth_delta->all_items = all_items;
		truth_delta->all_blocks = all_blocks;
		truth_delta->items_w = gpu_items_.row_w;
		truth_delta->items_h = gpu_items_.rows;
		truth_delta->items_layers = gpu_items_.pages;
		truth_delta->blocks_w = gpu_blocks_.row_w;
		truth_delta->blocks_h = gpu_blocks_.rows;
		truth_delta->blocks_layers = gpu_blocks_.pages;
		auto copy_rec_pages = [](const beltn::Records &rec, bool all, std::vector<std::pair<int, std::vector<float>>> &dst) {
			const size_t pf = size_t(std::max(0, rec.page_floats));
			if (pf == 0) {
				return;
			}
			auto copy_one = [&](int p) {
				if (p < 0 || p >= rec.pages) {
					return;
				}
				const size_t off = size_t(p) * pf;
				std::vector<float> buf(pf, 0.0f);
				if (off < rec.data.size()) {
					const size_t avail = std::min(pf, rec.data.size() - off);
					std::memcpy(buf.data(), rec.data.data() + off, avail * sizeof(float));
				}
				dst.emplace_back(p, std::move(buf));
			};
			if (all) {
				dst.reserve(size_t(std::max(0, rec.pages)));
				for (int p = 0; p < rec.pages; ++p) {
					copy_one(p);
				}
			} else {
				dst.reserve(rec.dirty.size());
				for (int p : rec.dirty) {
					copy_one(p);
				}
			}
		};
		copy_rec_pages(gpu_items_, all_items, truth_delta->items_pages);
		copy_rec_pages(gpu_blocks_, all_blocks, truth_delta->blocks_pages);
		if (need_truth_full || lines_img.is_valid()) {
			truth_delta->has_lines = true;
			truth_delta->lines = gpu_lines_buf_;
		}
		if (need_truth_full || geo_img.is_valid()) {
			truth_delta->has_geo = true;
			truth_delta->geo = gpu_geo_buf_;
		}
		truth_delta->base = gpu_base_;
		truth_delta->reset_gen = gpu_reset_gen_;
		truth_delta->kinds.reserve(gpu_kinds_.size());
		for (const auto &kv : gpu_kinds_) {
			const GpuKind &gk = kv.second;
			if (gk.top > 0) {
				GpuKindDelta kd;
				kd.key = kv.first;
				kd.base = gk.base;
				kd.top = gk.top;
				kd.cap = gk.cap;
				truth_delta->kinds.push_back(kd);
			}
		}
		gpu_truth_tbl_seeded_ = true;
		gpu_truth_tbl_reset_gen_ = gpu_reset_gen_;
		gpu_truth_tbl_relayouts_ = cur_relayouts;
		gpu_truth_tbl_items_pages_ = gpu_items_.pages;
		gpu_truth_tbl_blocks_pages_ = gpu_blocks_.pages;
	}
	Dictionary items_pages = gpu_items_.take_pages();
	Dictionary blocks_pages = gpu_blocks_.take_pages();
	const int64_t us = beltn::now_us() - t_start;
	{
		std::lock_guard<std::mutex> fl(frame_stats_mx_);
		st_skip_run_ = 0;
		st_culled_ += culled_delta;
		st_evl_n_ = int64_t(snap_evl_.size());
		st_gpu_items_pages_dirty_ += int64_t(Array(items_pages[sn_pages_]).size());
		st_gpu_blocks_pages_dirty_ += int64_t(Array(blocks_pages[sn_pages_]).size());
		st_gpu_active_smooth_blks_ = int64_t(gpu_active_smooth_blks_.size());
		st_gpu_active_smooth_recs_ = int64_t(gpu_active_smooth_recs_.size());
		st_gpu_mv_kind_scans_ += mv_kind_scans_delta;
		st_gpu_mv_slot_evals_ += mv_slot_evals_delta;
		gpu_snapshot_table_stats_locked();
		st_drawn_ = total_used;
		st_eval_us_ += us;
		st_frames_++;
		st_frame_max_us_ = std::max(st_frame_max_us_, us);
		st_frames_over1_ += us > 1000 ? 1 : 0;
	}

	out.valid = true;
	out.skipped = false;
	out.empty = false;
	out.force_clear = gpu_force_clear_pending_;
	gpu_force_clear_pending_ = false;
	out.base = gpu_base_;
	out.clock_rel = double(clk_rel);
	out.height = double(cfg.height);
	out.pts_start = gpu_pts_start_;
	out.line_count = gpu_lines_count_;
	out.items_pages = items_pages;
	out.blocks_pages = blocks_pages;
	out.lines_img = lines_img;
	out.geo_img = geo_img;
	out.bounds = gpu_bounds_;
	out.bounds_changed = bounds_changed;
	out.tight_bounds = tight_bounds;
	out.drawn_items = total_used;
	out.rebanded = rebanded;
	out.reset_gen = gpu_reset_gen_;
	if (!gpu_deferred_band_keys_tmp_.empty()) {
		out.deferred_band_keys.assign(gpu_deferred_band_keys_tmp_.begin(), gpu_deferred_band_keys_tmp_.end());
	}
	out.meta.req_tick = drawn;
	out.meta.req_square = (use_job_cfg && cfg.draw_sq_on)
			? Vector3(cfg.draw_sq[0], cfg.draw_sq[1], cfg.draw_sq[2])
			: req_square;
	out.meta.height = cfg.height;
	out.meta.cap_tick = snap->cap_tick;
	out.meta.snap_epoch = snap->epoch;
	out.meta.live_seq = my_live_seq;
	out.snap = snap;
	out.gsnap = gsnap;
	out.drawn_mask = snap_drawn_;
	out.truth_delta = std::move(truth_delta);
	return true;
}
