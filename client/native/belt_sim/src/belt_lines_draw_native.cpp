// BeltLinesDrawNative: see belt_lines_draw_native.h. GPL-3.0 like the rest of Zenith.

#include <iterator>
#include "belt_lines_draw_native.h"

#include <map>
#include <tuple>

#include <thread>

#include "belt_curve_map.h"
#include "belt_native_common.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <unordered_set>

#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/worker_thread_pool.hpp>
#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace lines_v2;

namespace {

constexpr int K_STRAIGHT = 1;
constexpr int K_CURVE = 2;
constexpr int K_UG_HIDDEN = 4;

int64_t now_us() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

} // namespace

// ------------------------------------------------------------------ setup

BeltLinesDrawNative::BeltLinesDrawNative() {
	sn_epoch_ = StringName("epoch");
	sn_dressed_ = StringName("dressed");
	sn_prepare_band_key_ = StringName("prepare_band_key");
	sn_variant_count_ = StringName("variant_count");
	sn_turns_ = StringName("turns");
	sn_prepare_ = StringName("prepare");
	sn_lift_ = StringName("lift");
	sn_pile_step_ = StringName("pile_step");
	sn_put_mv_ = StringName("put_mv");
	sn_put_records_ = StringName("put_records");
	sn_restore_records_ = StringName("restore_records");
	sn_restore_kind_ = StringName("restore_kind");
	sn_set_bounds_ = StringName("set_bounds");
	sn_mv_mode_ = StringName("mv_mode");
	sn_mv_max_band_ = StringName("mv_max_band");
	sn_pages_ = StringName("pages");
	sn_all_ = StringName("all");
	sn_f3d_v2_items_ = StringName("f3d_v2_items");
	sn_f3d_v2_blocks_ = StringName("f3d_v2_blocks");
	sn_f3d_v2_lines_ = StringName("f3d_v2_lines");
	sn_f3d_v2_geo_ = StringName("f3d_v2_geo");
	sn_f3d_v2_params_ = StringName("f3d_v2_params");
	OS *os = OS::get_singleton();
	if (os != nullptr) {
		auto scan_args = [&](const PackedStringArray &args) {
			for (int64_t i = 0; i < args.size(); ++i) {
				const String a = args[i];
				if (a == "--belt-v2-lines-seq-guard=off" || a == "--belt-v2-lines-seq-guard=false" || a == "--belt-v2-lines-seq-guard=0") {
					lines_seq_guard_ = false;
				} else if (a == "--belt-v2-lines-seq-guard=on" || a == "--belt-v2-lines-seq-guard=true" || a == "--belt-v2-lines-seq-guard=1" || a == "--belt-v2-lines-seq-guard") {
					lines_seq_guard_ = true;
				} else if (a == "--belt-v2-turn-ghost=off" || a == "--belt-v2-turn-ghost=old") {
					turn_ghost_ = false;
				} else if (a == "--belt-v2-turn-ghost=on" || a == "--belt-v2-turn-ghost") {
					turn_ghost_ = true;
				} else if (a.begins_with("--belt-v2-gpu-audit=")) {
					set_gpu_audit_mode(a.substr(20));
				} else if (a == "--belt-v2-pipe-depth=0" || a == "--belt-v2-pipe-depth=off") {
					pipe_depth_ = 0;
					pipe_depth_explicit_ = true;
				} else if (a == "--belt-v2-pipe-depth=1" || a == "--belt-v2-pipe-depth=on") {
					pipe_depth_ = 1;
					pipe_depth_explicit_ = true;
				} else if (a.begins_with("--belt-v2-smooth-mode=")) {
					set_smooth_mode(a.substr(22));
				} else if (a == "--belt-v2-gpu-shadow=on" || a == "--belt-v2-gpu-shadow=true" || a == "--belt-v2-gpu-shadow=1") {
					gpu_shadow_on_.store(true, std::memory_order_release);
				} else if (a == "--belt-v2-gpu-shadow=off" || a == "--belt-v2-gpu-shadow=false" || a == "--belt-v2-gpu-shadow=0") {
					gpu_shadow_on_.store(false, std::memory_order_release);
				} else if (a == "--belt-v2-mv-fast=off" || a == "--belt-v2-mv-fast=false" || a == "--belt-v2-mv-fast=0") {
					gpu_mv_fast_.store(false, std::memory_order_release);
				} else if (a == "--belt-v2-mv-fast=on" || a == "--belt-v2-mv-fast=true" || a == "--belt-v2-mv-fast=1") {
					gpu_mv_fast_.store(true, std::memory_order_release);
				} else if (a == "--belt-v2-snap-delta=off" || a == "--belt-v2-snap-delta=false" || a == "--belt-v2-snap-delta=0") {
					snap_delta_on_.store(false, std::memory_order_release);
				} else if (a == "--belt-v2-snap-delta=on" || a == "--belt-v2-snap-delta=true" || a == "--belt-v2-snap-delta=1") {
					snap_delta_on_.store(true, std::memory_order_release);
				} else if (a == "--belt-v2-gpu-worker=wtp") {
					gpu_worker_wtp_.store(true, std::memory_order_release);
				} else if (a == "--belt-v2-gpu-worker=cpp" || a == "--belt-v2-gpu-worker=thread") {
					gpu_worker_wtp_.store(false, std::memory_order_release);
				}
			}
		};
		scan_args(os->get_cmdline_args());
		scan_args(os->get_cmdline_user_args());
	}
}

int64_t BeltLinesDrawNative::item_of_key(int64_t key) {
	return key >= 0 ? int64_t((key % BAND_STEP) % VARIANT_STEP) : (-key - 1);
}

bool BeltLinesDrawNative::ensure_kind_info(Object *cards_obj, std::unordered_map<int64_t, KindSent> &cache, int64_t base_id) {
	if (cards_obj == nullptr) {
		return true;
	}
	auto it = cache.find(base_id);
	if (it != cache.end() && it->second.dressed) {
		return true;
	}
	bool dressed = bool(cards_obj->call(sn_dressed_, base_id));
	int variants = int(cards_obj->call(sn_variant_count_, base_id));
	bool turns = bool(cards_obj->call(sn_turns_, base_id));
	if (it != cache.end() && it->second.dressed == dressed && it->second.variants == variants && it->second.turns == turns) {
		return dressed;
	}
	if (!dressed) {
		cards_obj->call(sn_prepare_, base_id);
		dressed = bool(cards_obj->call(sn_dressed_, base_id));
		variants = int(cards_obj->call(sn_variant_count_, base_id));
		turns = bool(cards_obj->call(sn_turns_, base_id));
	}
	const Variant lift_v = cards_obj->call(sn_lift_, base_id);
	const double lift_y = (lift_v.get_type() == Variant::VECTOR3) ? double(Vector3(lift_v).y) : 0.0;
	const double pile = double(cards_obj->call(sn_pile_step_, base_id));
	set_kind_full(int(base_id), variants, lift_y, pile, turns);
	KindSent ks;
	ks.dressed = dressed;
	ks.variants = variants;
	ks.turns = turns;
	cache[base_id] = ks;
	return dressed;
}

void BeltLinesDrawNative::reset_tables() {
	index_ok_ = false;
	hist_writes_++;
	lr_off_.clear(); // (the next capture builds the index again)
	recs_.clear();
	rec_free_.clear();
	live_recs_count_ = 0;
	by_uid_.clear();
	rl_done_.clear();
	blocks_.clear();
	blk_free_.clear();
	line_blks_.clear();
	ghost_line_blks_.clear();
	line_recs_.clear();
	cross_line_recs_.clear();
	tmp_rec_work_.clear();
	tmp_blk_work_.clear();
	line_mod_gen_.clear();
	cap_line_gen_.clear();
	retired_pending_ = false;
	retired_all_pending_ = false;
	retired_relay_lines_.clear();
	retired_line_flag_.clear();
	live_blocks_count_ = 0;
	moving_.clear();
	mirrors_.clear();
	cons_lines_.clear();
	cons_line_flag_.clear();
	resync_stamp_ = 0;
	resync_cur_stamp_ = 0;
	snap_epoch_++;
	topo_gen_++;
	snap_pruned_t0_ = INT64_MIN;
	{
		std::lock_guard<std::mutex> pm(pos_uid_mx_);
		pos_uid_epoch_ = ~0ull;
		pos_uid_gen_ = ~0ull;
		pos_uid_map_.clear();
	}
	clear_snap_locked();
	cap_tick_.store(INT64_MIN, std::memory_order_release);
	tables_from_.store(INT64_MIN, std::memory_order_release);
	seen_ticks_ = -1;
	seen_rewound_ = 0;
	seen_lines_ = 0;
	seen_patches_ = 0;
	lay_.clear();
	lay_speed_.clear();
	lay_ok_ = false;
	lay_geo_.reset();
	lay_seq_ = -1;
	lay_epoch_ = -2;
	ghosts_.clear();
	// (draw_snap CPU path: bufs_ and chunks_ are frame-owned, never touched from capture_impl() on the worker)
	if (!snap_cpu_on()) {
		for (auto &kv : bufs_) {
			kv.second.n = 0;
		}
		for (Chunk &c : chunks_) {
			c.outs.clear();
		}
	}
	if (!snap_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		gpu_reset();
	}
}

void BeltLinesDrawNative::finish_pending_attach_locked() {
	Ref<BeltLinesNative> target;
	{
		std::lock_guard<std::mutex> al(pend_attach_mx_);
		if (!pend_attach_has_.load(std::memory_order_acquire)) {
			return;
		}
		target = pend_attach_eng_;
		pend_attach_eng_.unref();
		pend_attach_has_.store(false, std::memory_order_release);
	}
	const bool preserve_snap = snap_on() && published_snap_ != nullptr && engine_.ptr() == target.ptr();
	std::shared_ptr<const EvalSnap> prev_pub_snap;
	std::shared_ptr<const GeoSnap> prev_pub_geo;
	int64_t prev_geo_gen = published_geo_gen_;
	int64_t prev_geo_epoch = published_snap_geo_epoch_;
	uint64_t prev_piece_seq = published_snap_piece_seq_;
	bool prev_pub_ready = published_snap_ready_;
	if (preserve_snap) {
		std::lock_guard<std::mutex> sl(snap_mx_);
		prev_pub_snap = published_snap_;
		prev_pub_geo = published_geo_;
	}
	engine_ = target;
	eng_ = engine_.is_valid() ? &engine_->core() : nullptr;
	reset_tables();
	if (preserve_snap && prev_pub_snap) {
		std::lock_guard<std::mutex> sl(snap_mx_);
		published_snap_ = std::move(prev_pub_snap);
		published_geo_ = std::move(prev_pub_geo);
		published_geo_gen_ = prev_geo_gen;
		published_snap_geo_epoch_ = prev_geo_epoch;
		published_snap_piece_seq_ = prev_piece_seq;
		published_snap_ready_ = prev_pub_ready;
	}
	if (!snap_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		gpu_force_clear_pending_ = false;
		gpu_reset();
		gpu_snap_reset();
	}
	for (auto &kv : bufs_) {
		kv.second.n = 0;
	}
	for (Chunk &c : chunks_) {
		c.outs.clear();
	}
	smooth_.clear();
	smooth_epoch_ = 0;
	snap_drawn_key_ok_ = false;
	snap_drawn_valid_epoch_ = 0;
	view_q_valid_ = false;
	snap_view_q_valid_ = false;
	geo_dirty_.store(true, std::memory_order_release);
	cpu_shown_.clear();
	cpu_aabb_sent_.clear();
	cpu_kinds_sent_.clear();
}

void BeltLinesDrawNative::attach(const Ref<BeltLinesNative> &engine) {
	// Never call synchronous engine->wait() / wait_engine() on the main thread:
	// if either engine's worker is busy or tables_mx_ is held, queue lock-free attach
	// and keep rendering the previous immutable EvalSnap until the new generation publishes.
	const bool cur_busy = engine_.is_valid() && engine_->busy();
	const bool new_busy = engine.is_valid() && engine->busy();
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (cur_busy || new_busy || !lk.owns_lock()) {
		std::lock_guard<std::mutex> al(pend_attach_mx_);
		pend_attach_eng_ = engine;
		pend_attach_has_.store(true, std::memory_order_release);
		return;
	}
	{
		std::lock_guard<std::mutex> al(pend_attach_mx_);
		pend_attach_eng_.unref();
		pend_attach_has_.store(false, std::memory_order_release);
	}
	engine_ = engine;
	eng_ = engine.is_valid() ? &engine->core() : nullptr;
	reset_tables();
	{
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		gpu_force_clear_pending_ = false;
		gpu_reset();
		gpu_snap_reset();
	}
	for (auto &kv : bufs_) {
		kv.second.n = 0;
	}
	for (Chunk &c : chunks_) {
		c.outs.clear();
	}
	smooth_.clear();
	smooth_epoch_ = 0;
	snap_drawn_key_ok_ = false;
	snap_drawn_valid_epoch_ = 0;
	view_q_valid_ = false;
	snap_view_q_valid_ = false;
	geo_dirty_.store(true, std::memory_order_release);
	cpu_shown_.clear();
	cpu_aabb_sent_.clear();
	cpu_kinds_sent_.clear();
	{
		std::lock_guard<std::mutex> glk(gpu_staged_mx_);
		gpu_staged_[0] = GpuStagedFrame();
		gpu_staged_[1] = GpuStagedFrame();
		gpu_stage_write_idx_ = 0;
		gpu_stage_read_idx_ = 0;
		gpu_stage_queued_ = 0;
		gpu_requeue_.clear();
	}
}

void BeltLinesDrawNative::clear() {
	gpu_worker_stop();
	wait_engine();
	std::lock_guard<std::mutex> lk(tables_mx_);
	{
		std::lock_guard<std::mutex> al(pend_attach_mx_);
		pend_attach_eng_.unref();
		pend_attach_has_.store(false, std::memory_order_release);
	}
	reset_tables();
	{
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		gpu_force_clear_pending_ = true;
		gpu_reset();
		gpu_snap_reset();
	}
	for (auto &kv : bufs_) {
		kv.second.n = 0;
	}
	for (Chunk &c : chunks_) {
		c.outs.clear();
	}
	smooth_.clear();
	smooth_epoch_ = 0;
	snap_drawn_key_ok_ = false;
	snap_drawn_valid_epoch_ = 0;
	view_q_valid_ = false;
	snap_view_q_valid_ = false;
	geo_dirty_.store(true, std::memory_order_release);
	cpu_shown_.clear();
	cpu_aabb_sent_.clear();
	cpu_kinds_sent_.clear();
	{
		std::lock_guard<std::mutex> glk(gpu_staged_mx_);
		gpu_staged_[0] = GpuStagedFrame();
		gpu_staged_[1] = GpuStagedFrame();
		gpu_stage_write_idx_ = 0;
		gpu_stage_read_idx_ = 0;
		gpu_stage_queued_ = 0;
		gpu_requeue_.clear();
	}
}

void BeltLinesDrawNative::apply_op(const Pend &op) {
	switch (op.type) {
		case 0:
		case 1:
			for (int64_t i = 0; i + 9 < int64_t(op.meta.size()); i += 10) {
				std::vector<int32_t> m(9);
				for (int k = 0; k < 9; ++k) {
					m[k] = int32_t(op.meta[size_t(i + 1 + k)]);
				}
				metas_[op.meta[size_t(i)]] = m;
				metas_gen_.fetch_add(1, std::memory_order_acq_rel);
				if (op.type == 1 && meta_relay_) {
					geo_keys_.push_back(op.meta[size_t(i)]);
				}
			}
			if (op.type == 0) {
				geo_dirty_.store(true, std::memory_order_release);
			} else if (meta_relay_ && !geo_keys_.empty()) {
				geo_keys_pend_.store(true, std::memory_order_release);
			}
			break;
		case 2:
			height_ = float(op.x);
			{
				std::lock_guard<std::mutex> vl(view_mx_);
				view_cfg_.height = height_;
			}
			break;
		case 3:
			curve_blend_ = op.x;
			metas_gen_.fetch_add(1, std::memory_order_acq_rel);
			geo_dirty_.store(true, std::memory_order_release);
			break;
		case 4: {
			KindInfo k;
			k.variants = op.b;
			k.lift = float(op.x);
			k.pile = float(op.y);
			k.turns = op.c != 0;
			auto prev = kinds_.find(op.a);
			const bool changed = prev == kinds_.end() || prev->second.variants != k.variants || prev->second.lift != k.lift ||
					prev->second.pile != k.pile || prev->second.turns != k.turns;
			kinds_[op.a] = k;
			if (changed) {
				std::lock_guard<std::mutex> vl(view_mx_);
				view_kinds_mut_[op.a] = k;
				view_cfg_.kinds = std::make_shared<std::unordered_map<int32_t, KindInfo>>(view_kinds_mut_);
				view_cfg_.kinds_gen++;
			}
			if (gpu_legacy_on() && changed) {
				mark_gpu_kind_dirty(op.a);
			}
			break;
		}
		case 5: {
			const bool split = op.a != 0;
			const Vector3 anchor(float(op.x), float(op.y), float(op.z));
			const Vector2 jit(op.jx, op.jy);
			auto same_d = [](double a, double b) {
				if (!std::isfinite(a) || !std::isfinite(b)) {
					return a == b;
				}
				return std::fabs(a - b) < 1e-4;
			};
			const bool thresh_chg = (split != gpu_lod_split_ || !same_d(op.d1, gpu_lod_d1_) || !same_d(op.d2, gpu_lod_d2_) || jit != gpu_lod_jit_);
			if (thresh_chg) {
				gpu_lod_thresh_dirty_.store(true, std::memory_order_release);
			}
			gpu_lod_split_ = split;
			gpu_lod_anchor_ = anchor;
			gpu_lod_d1_ = op.d1;
			gpu_lod_d2_ = op.d2;
			gpu_lod_jit_ = jit;
			{
				std::lock_guard<std::mutex> vl(view_mx_);
				view_cfg_.lod_split = split;
				view_cfg_.lod_anchor = anchor;
				view_cfg_.lod_d1 = op.d1;
				view_cfg_.lod_d2 = op.d2;
				view_cfg_.lod_jit = jit;
				if (thresh_chg) {
					view_cfg_.lod_thresh_gen++;
				}
			}
			break;
		}
		case 6:
			view_on_ = true;
			view_[0] = float(op.x);
			view_[1] = float(op.y);
			view_[2] = float(op.d1);
			view_[3] = float(op.d2);
			{
				std::lock_guard<std::mutex> vl(view_mx_);
				view_cfg_.view_on = true;
				view_cfg_.view[0] = view_[0];
				view_cfg_.view[1] = view_[1];
				view_cfg_.view[2] = view_[2];
				view_cfg_.view[3] = view_[3];
			}
			break;
		case 7:
			view_on_ = false;
			view_q_valid_ = false;
			snap_view_q_valid_ = false;
			{
				std::lock_guard<std::mutex> vl(view_mx_);
				view_cfg_.view_on = false;
			}
			break;
		default:
			break;
	}
}

void BeltLinesDrawNative::apply_pending_locked() {
	if (pend_n_.load() == 0) {
		return;
	}
	std::vector<Pend> ops;
	{
		std::lock_guard<std::mutex> lk(pend_mx_);
		ops.swap(pend_);
		pend_n_.store(0);
	}
	for (const Pend &op : ops) {
		apply_op(op);
	}
}

void BeltLinesDrawNative::submit(Pend &&op) {
	if (!defer_setters_) {
		std::lock_guard<std::mutex> lk(tables_mx_);
		apply_op(op);
		return;
	}
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (lk.owns_lock()) {
		apply_pending_locked();
		apply_op(op);
		return;
	}
	std::lock_guard<std::mutex> pl(pend_mx_);
	const bool count_deferred = op.type <= 5;
	pend_.push_back(std::move(op));
	pend_n_.fetch_add(1);
	if (count_deferred) {
		st_deferred_.fetch_add(1, std::memory_order_relaxed);
	}
}

void BeltLinesDrawNative::set_pieces(const PackedInt64Array &meta) {
	Pend op;
	op.type = 0;
	op.meta.assign(meta.ptr(), meta.ptr() + meta.size());
	submit(std::move(op));
}

void BeltLinesDrawNative::set_height(double h) {
	if (snap_on()) {
		std::lock_guard<std::mutex> vl(view_mx_);
		view_cfg_.height = float(h);
		return;
	}
	Pend op;
	op.type = 2;
	op.x = h;
	submit(std::move(op));
}

void BeltLinesDrawNative::set_curve_blend(double b) {
	Pend op;
	op.type = 3;
	op.x = b;
	submit(std::move(op));
}

void BeltLinesDrawNative::set_kind(int kind, int variants, double lift, double pile) {
	set_kind_full(kind, variants, lift, pile, true);
}

void BeltLinesDrawNative::set_kind_full(int kind, int variants, double lift, double pile, bool turns) {
	if (snap_on()) {
		KindInfo k;
		k.variants = variants;
		k.lift = float(lift);
		k.pile = float(pile);
		k.turns = turns;
		std::lock_guard<std::mutex> vl(view_mx_);
		auto prev = view_kinds_mut_.find(kind);
		const bool changed = prev == view_kinds_mut_.end() || prev->second.variants != k.variants ||
				prev->second.lift != k.lift || prev->second.pile != k.pile || prev->second.turns != k.turns;
		if (changed) {
			view_kinds_mut_[kind] = k;
			view_cfg_.kinds = std::make_shared<std::unordered_map<int32_t, KindInfo>>(view_kinds_mut_);
			view_cfg_.kinds_gen++;
		}
		return;
	}
	Pend op;
	op.type = 4;
	op.a = kind;
	op.b = variants;
	op.c = turns ? 1 : 0;
	op.x = lift;
	op.y = pile;
	submit(std::move(op));
}

void BeltLinesDrawNative::set_lod_bands(bool split, const Vector3 &anchor, double d1, double d2, const Vector2 &jit) {
	if (snap_on()) {
		auto same_d = [](double a, double b) {
			if (!std::isfinite(a) || !std::isfinite(b)) {
				return a == b;
			}
			return std::fabs(a - b) < 1e-4;
		};
		std::lock_guard<std::mutex> vl(view_mx_);
		if (split != view_cfg_.lod_split || !same_d(d1, view_cfg_.lod_d1) || !same_d(d2, view_cfg_.lod_d2) || jit != view_cfg_.lod_jit) {
			view_cfg_.lod_thresh_gen++;
		}
		view_cfg_.lod_split = split;
		view_cfg_.lod_anchor = anchor;
		view_cfg_.lod_d1 = d1;
		view_cfg_.lod_d2 = d2;
		view_cfg_.lod_jit = jit;
		return;
	}
	Pend op;
	op.type = 5;
	op.a = split ? 1 : 0;
	op.x = anchor.x;
	op.y = anchor.y;
	op.z = anchor.z;
	op.d1 = d1;
	op.d2 = d2;
	op.jx = jit.x;
	op.jy = jit.y;
	submit(std::move(op));
}

// One piece's geometry from its meta (belt_items.gd _arc + belt_lane_inset.gd, sampled for a curve).
BeltLinesDrawNative::Geo BeltLinesDrawNative::geo_of(size_t i) const {
	auto it = metas_.find(eng_->pieces[i].key);
	return it == metas_.end() ? Geo() : geo_from_meta(it->second);
}

BeltLinesDrawNative::Geo BeltLinesDrawNative::geo_from_meta(const std::vector<int32_t> &m) const {
	Geo g;
	g.has = true;
	g.hidden = m[0] == K_UG_HIDDEN;
	g.meta_len = m[1];
	bool done = false;
	if (m[0] == K_CURVE) {
		// belt_items.gd _arc + belt_lane_inset.gd curve_arc / curve_xy (belt_curve_map.h), sampled.
		double ax = m[3], ay = m[4], bx = m[5], by = m[6], cx = m[7], cy = m[8];
		double d = 2.0 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by));
		if (std::fabs(d) > 1e-6) {
			double a2 = ax * ax + ay * ay, b2 = bx * bx + by * by, c2 = cx * cx + cy * cy;
			double ux = (a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / d;
			double uy = (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / d;
			double r0 = std::hypot(ax - ux, ay - uy);
			double a0 = std::atan2(ay - uy, ax - ux);
			double a1 = std::atan2(cy - uy, cx - ux);
			double sweep = std::remainder(a1 - a0, 2.0 * beltcurve::PI_D);
			beltcurve::Profile prof = beltcurve::build(r0, sweep, double(m[1]), curve_blend_);
			g.n = CURVE_PTS;
			for (int k = 0; k < CURVE_PTS; ++k) {
				double fr = double(k) / double(CURVE_PTS - 1);
				double u = fr, r = r0;
				if (prof.on) {
					beltcurve::at(prof, fr, u, r);
				}
				double a = a0 + sweep * u;
				g.x[k] = float((ux + std::cos(a) * r) / 256.0);
				g.z[k] = float((uy + std::sin(a) * r) / 256.0);
			}
			done = true;
		}
	}
	if (!done) {
		g.n = 2;
		g.x[0] = float(m[3] / 256.0);
		g.z[0] = float(m[4] / 256.0);
		g.x[1] = float(m[7] / 256.0);
		g.z[1] = float(m[8] / 256.0);
	}
	g.x0 = g.x1 = g.x[0];
	g.z0 = g.z1 = g.z[0];
	for (int k = 1; k < g.n; ++k) {
		g.x0 = std::min(g.x0, g.x[k]);
		g.x1 = std::max(g.x1, g.x[k]);
		g.z0 = std::min(g.z0, g.z[k]);
		g.z1 = std::max(g.z1, g.z[k]);
	}
	return g;
}

void BeltLinesDrawNative::rebuild_geo() {
	geo_dirty_.store(false, std::memory_order_release);
	geo_keys_.clear(); // (every piece laid from its meta as it is now)
	geo_keys_pend_.store(false, std::memory_order_release);
	geo_gen_++;
	topo_gen_++;
	drawn_key_ok_ = false;
	geo_.assign(eng_ ? eng_->pieces.size() : 0, Geo());
	geo_pieces_ = geo_.size();
	if (!eng_) {
		return;
	}
	geo_epoch_seen_ = eng_->geo_epoch();
	geo_seq_ = eng_->piece_seq();
	for (size_t i = 0; i < eng_->pieces.size(); ++i) {
		geo_[i] = geo_of(i);
	}
}

// (M2 step 6) The geometry up to the engine's piece table: only the pieces Engine::patch changed laid again (every one
// when the engine was built again or the log no longer reaches back). Called with the tables locked.
void BeltLinesDrawNative::refresh_geo() {
	if (!eng_) {
		return;
	}
	const int64_t gen0 = geo_gen_;
	if (geo_dirty_.load(std::memory_order_acquire) || geo_epoch_seen_ != eng_->geo_epoch()) {
		rebuild_geo();
	} else if (eng_->piece_seq() == geo_seq_) {
		if (geo_pieces_ != eng_->pieces.size()) {
			rebuild_geo();
		}
	} else {
		std::vector<int64_t> keys;
		if (!eng_->pieces_since(geo_seq_, geo_epoch_seen_, keys)) {
			rebuild_geo();
		} else {
			geo_.resize(eng_->pieces.size());
			topo_gen_++;
			for (int64_t k : keys) {
				const int32_t pi = eng_->piece_index(k);
				if (pi >= 0) {
					geo_[size_t(pi)] = geo_of(size_t(pi));
				}
			}
			geo_pieces_ = geo_.size();
			geo_seq_ = eng_->piece_seq();
			geo_gen_++;
			drawn_key_ok_ = false;
		}
	}
	if (!geo_keys_.empty()) {
		// (items-move) a patch's pieces laid before their meta arrived (no geometry: their items drawn nowhere near the
		// belt, so a walk into new belts showed none): laid again now that it has
		bool any = false;
		for (int64_t k : geo_keys_) {
			const int32_t pi = eng_->piece_index(k);
			// (only a piece laid with no meta: one laid from an older meta keeps it until the engine lays it again, so a
			// meta sent ahead of its patch still changes the drawing with the patch's capture, EvalSnap and GeoSnap together;
			// Bug 10: if the patch already changed eng_->pieces[pi].length and this meta is the late one matching it, heal now.)
			if (pi >= 0 && size_t(pi) < geo_.size()) {
				const bool cur_has = geo_[size_t(pi)].has;
				bool stale_len = false;
				if (cur_has && geo_seq_ == eng_->piece_seq()) {
					auto mit = metas_.find(k);
					if (mit != metas_.end()) {
						const int32_t meta_len = mit->second[1];
						const int32_t eng_len = eng_->pieces[size_t(pi)].length;
						stale_len = (geo_[size_t(pi)].meta_len != eng_len && meta_len == eng_len);
					}
				}
				if (!cur_has || stale_len) {
					geo_[size_t(pi)] = geo_of(size_t(pi));
					any = any || geo_[size_t(pi)].has;
				}
			}
		}
		geo_keys_.clear();
		if (any) {
			geo_gen_++;
			drawn_key_ok_ = false;
		}
	}
	geo_keys_pend_.store(false, std::memory_order_release);
	if (snap_on() && (geo_gen_ != gen0 || geo_gen_ != published_geo_gen_)) {
		// Only publish standalone geo update when both geo_epoch and piece_seq match the published EvalSnap
		// (mid-patch/rebuild publishes both GeoSnap and EvalSnap atomically together at the end of capture_impl()).
		if (!published_snap_ready_ || (geo_epoch_seen_ == published_snap_geo_epoch_ && geo_seq_ == published_snap_piece_seq_)) {
			publish_geo_locked();
		}
	}
}

void BeltLinesDrawNative::sync_geo() {
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	refresh_geo();
}

void BeltLinesDrawNative::update_pieces(const PackedInt64Array &meta) {
	Pend op;
	op.type = 1;
	op.meta.assign(meta.ptr(), meta.ptr() + meta.size());
	submit(std::move(op));
}

// ------------------------------------------------------------------ the tables

void BeltLinesDrawNative::bump_line_gen(int32_t li) {
	if (li < 0 || li >= GHOST_LINE) {
		return;
	}
	if (size_t(li) >= line_mod_gen_.size()) {
		line_mod_gen_.resize(size_t(li) + 1, 0);
	}
	line_mod_gen_[size_t(li)]++;
}

void BeltLinesDrawNative::mark_retired_line(int32_t li) {
	if (li < 0 || li >= GHOST_LINE) {
		return;
	}
	if (size_t(li) >= retired_line_flag_.size()) {
		retired_line_flag_.resize(size_t(li) + 1, 0);
	}
	if (!retired_line_flag_[size_t(li)]) {
		retired_line_flag_[size_t(li)] = 1;
		retired_relay_lines_.push_back(li);
	}
}

void BeltLinesDrawNative::block_set_line_index(int32_t bi, int32_t line) {
	if (bi < 0 || size_t(bi) >= blocks_.size()) {
		return;
	}
	DBlock &b = blocks_[size_t(bi)];
	const int32_t old_line = b.line;
	const int32_t old_pos = b.line_pos;
	if (old_pos >= 0) {
		if (old_line >= GHOST_LINE) {
			if (size_t(old_pos) < ghost_line_blks_.size() && ghost_line_blks_[size_t(old_pos)] == bi) {
				const int32_t last_bi = ghost_line_blks_.back();
				ghost_line_blks_[size_t(old_pos)] = last_bi;
				blocks_[size_t(last_bi)].line_pos = old_pos;
				ghost_line_blks_.pop_back();
			}
		} else if (old_line >= 0 && size_t(old_line) < line_blks_.size()) {
			auto &vec = line_blks_[size_t(old_line)];
			if (size_t(old_pos) < vec.size() && vec[size_t(old_pos)] == bi) {
				const int32_t last_bi = vec.back();
				vec[size_t(old_pos)] = last_bi;
				blocks_[size_t(last_bi)].line_pos = old_pos;
				vec.pop_back();
			}
		}
		b.line_pos = -1;
	}
	b.line = line;
	if (line >= GHOST_LINE) {
		b.line_pos = int32_t(ghost_line_blks_.size());
		ghost_line_blks_.push_back(bi);
	} else if (line >= 0) {
		if (size_t(line) >= line_blks_.size()) {
			line_blks_.resize(size_t(line) + 1);
		}
		auto &vec = line_blks_[size_t(line)];
		b.line_pos = int32_t(vec.size());
		vec.push_back(bi);
	}
}

void BeltLinesDrawNative::rec_remove_line_index(int32_t ri) {
	if (ri < 0 || size_t(ri) >= recs_.size()) {
		return;
	}
	ItemRec &r = recs_[size_t(ri)];
	if (r.idx_line >= 0 && size_t(r.idx_line) < line_recs_.size() && r.idx_line_pos >= 0) {
		auto &vec = line_recs_[size_t(r.idx_line)];
		if (size_t(r.idx_line_pos) < vec.size() && vec[size_t(r.idx_line_pos)] == ri) {
			const int32_t last_ri = vec.back();
			vec[size_t(r.idx_line_pos)] = last_ri;
			recs_[size_t(last_ri)].idx_line_pos = r.idx_line_pos;
			vec.pop_back();
		}
	}
	r.idx_line = -1;
	r.idx_line_pos = -1;
	if (r.idx_multi_pos >= 0 && size_t(r.idx_multi_pos) < cross_line_recs_.size() &&
			cross_line_recs_[size_t(r.idx_multi_pos)] == ri) {
		const int32_t last_ri = cross_line_recs_.back();
		cross_line_recs_[size_t(r.idx_multi_pos)] = last_ri;
		recs_[size_t(last_ri)].idx_multi_pos = r.idx_multi_pos;
		cross_line_recs_.pop_back();
	}
	r.idx_multi_pos = -1;
}

void BeltLinesDrawNative::rec_update_line_index(int32_t ri) {
	if (ri < 0 || size_t(ri) >= recs_.size()) {
		return;
	}
	ItemRec &r = recs_[size_t(ri)];
	if (!r.live || r.hist.empty()) {
		rec_remove_line_index(ri);
		return;
	}
	int32_t want_line = -1;
	bool multi = false;
	for (size_t k = r.hist.size(); k-- > 0;) {
		const int32_t bk = r.hist[k].blk;
		if (bk < 0 || size_t(bk) >= blocks_.size() || !blocks_[size_t(bk)].live) {
			continue;
		}
		const int32_t bl = blocks_[size_t(bk)].line;
		if (bl >= GHOST_LINE) {
			multi = true;
			continue;
		}
		if (bl >= 0) {
			if (want_line < 0) {
				want_line = bl;
			} else if (bl != want_line) {
				multi = true;
			}
		}
	}
	if (r.idx_line != want_line) {
		if (r.idx_line >= 0 && size_t(r.idx_line) < line_recs_.size() && r.idx_line_pos >= 0) {
			auto &oldv = line_recs_[size_t(r.idx_line)];
			if (size_t(r.idx_line_pos) < oldv.size() && oldv[size_t(r.idx_line_pos)] == ri) {
				const int32_t last_ri = oldv.back();
				oldv[size_t(r.idx_line_pos)] = last_ri;
				recs_[size_t(last_ri)].idx_line_pos = r.idx_line_pos;
				oldv.pop_back();
			}
		}
		r.idx_line = -1;
		r.idx_line_pos = -1;
		if (want_line >= 0) {
			if (size_t(want_line) >= line_recs_.size()) {
				line_recs_.resize(size_t(want_line) + 1);
			}
			auto &newv = line_recs_[size_t(want_line)];
			r.idx_line = want_line;
			r.idx_line_pos = int32_t(newv.size());
			newv.push_back(ri);
		}
	}
	if (multi) {
		if (r.idx_multi_pos < 0) {
			r.idx_multi_pos = int32_t(cross_line_recs_.size());
			cross_line_recs_.push_back(ri);
		}
	} else if (r.idx_multi_pos >= 0) {
		if (size_t(r.idx_multi_pos) < cross_line_recs_.size() &&
				cross_line_recs_[size_t(r.idx_multi_pos)] == ri) {
			const int32_t last_ri = cross_line_recs_.back();
			cross_line_recs_[size_t(r.idx_multi_pos)] = last_ri;
			recs_[size_t(last_ri)].idx_multi_pos = r.idx_multi_pos;
			cross_line_recs_.pop_back();
		}
		r.idx_multi_pos = -1;
	}
}

BeltLinesDrawNative::ItemRec *BeltLinesDrawNative::find_rec(uint64_t uid) {
	auto it = by_uid_.find(uid);
	return it == by_uid_.end() ? nullptr : &recs_[it->second];
}

int32_t BeltLinesDrawNative::rec_of(uint64_t uid, int32_t kind, int32_t stack) {
	auto it = by_uid_.find(uid);
	if (it != by_uid_.end()) {
		ItemRec &r = recs_[it->second];
		if (r.hist.empty() && (r.kind != kind || r.stack != stack)) {
			r.kind = kind;
			r.stack = stack;
			r.mod_seq = next_mod_seq_++;
			if (gpu_legacy_on()) {
				mark_gpu_rec_dirty(it->second);
			}
		}
		return it->second;
	}
	int32_t i;
	if (!rec_free_.empty()) {
		i = rec_free_.back();
		rec_free_.pop_back();
	} else {
		i = int32_t(recs_.size());
		recs_.emplace_back();
	}
	ItemRec &r = recs_[i];
	r.uid = uid;
	r.rec_gen = next_rec_gen_++;
	r.mod_seq = next_mod_seq_++;
	r.kind = kind;
	r.stack = stack;
	r.live = true;
	r.resync_seen = 0;
	live_recs_count_++;
	r.hist.clear();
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
	r.gpu_dead_queued = 0;
	r.gpu_leaving_queued = 0;
	r.gpu_line0 = -1;
	r.idx_line = -1;
	r.idx_line_pos = -1;
	r.idx_multi_pos = -1;
	hist_writes_++;
	by_uid_[uid] = i;
	if (gpu_legacy_on()) {
		mark_gpu_rec_dirty(i);
	}
	return i;
}

void BeltLinesDrawNative::add_entry(ItemRec &r, int64_t u, int32_t blk, int32_t off, int32_t kind, int32_t stack, bool is_consolidate) {
	(void)is_consolidate;
	const int32_t ekind = blk >= 0 ? kind : r.kind;
	const int32_t estack = blk >= 0 ? stack : r.stack;
	if (!r.hist.empty()) {
		Entry &l = r.hist.back();
		if (l.blk == blk && l.off == off && (blk < 0 || (l.kind == ekind && l.stack == estack))) {
			return;
		}
		if (l.from == u) {
			const int32_t prev_idx_line = r.idx_line;
			hist_writes_++;
			r.mod_seq = next_mod_seq_++;
			l.blk = blk;
			l.off = off;
			l.kind = ekind;
			l.stack = estack;
			if (blk >= 0) {
				r.kind = ekind;
				r.stack = estack;
				if (size_t(blk) < blocks_.size()) {
					bump_line_gen(blocks_[size_t(blk)].line);
				}
			}
			// (two entries alike in a row: the newer is not needed)
			if (r.hist.size() > 1) {
				const Entry &prev = r.hist[r.hist.size() - 2];
				if (prev.blk == blk && prev.off == off && (blk < 0 || (prev.kind == ekind && prev.stack == estack))) {
					r.hist.pop_back();
				}
			}
			bump_line_gen(prev_idx_line);
			rec_update_line_index(int32_t(&r - recs_.data()));
			bump_line_gen(r.idx_line);
			if (gpu_legacy_on()) {
				mark_gpu_rec_dirty(int32_t(&r - recs_.data()));
			}
			return;
		}
	}
	if (hist_keep_ && r.hist.size() == size_t(HISTORY_CAP)) {
		// (full) the oldest entry is the one a clock before the second's still reads: keep it, merge the second away
		const int64_t f0 = frame_t0_.load(std::memory_order_acquire);
		const int64_t floor_t = f0 >= INT64_MAX - 4 ? INT64_MIN + 4 : f0 - 1;
		// Before the first frame there is no drawn clock to protect. Do not
		// pin a retired block past the engine's entire rewind window while
		// dropping newer intervals. A standing block can be old and still live.
		bool expired = false;
		if (f0 == INT64_MAX && eng_) {
			const int64_t oldest = u - int64_t(eng_->window());
			const int32_t first = r.hist[0].blk;
			const int64_t end = first < 0 ? r.hist[1].from : blocks_[size_t(first)].dead;
			expired = end >= 0 && end < oldest;
		}
		if (!expired && r.hist[1].from > floor_t) {
			r.hist.erase_at(1);
			st_hist_merged_++;
		}
	}
	const int32_t prev_idx_line = r.idx_line;
	r.hist.push_back({ u, blk, off, ekind, estack });
	if (blk >= 0) {
		r.kind = ekind;
		r.stack = estack;
		if (size_t(blk) < blocks_.size()) {
			bump_line_gen(blocks_[size_t(blk)].line);
		}
	}
	bump_line_gen(prev_idx_line);
	rec_update_line_index(int32_t(&r - recs_.data()));
	bump_line_gen(r.idx_line);
	st_records_++;
	hist_writes_++;
	r.mod_seq = next_mod_seq_++;
	if (gpu_legacy_on()) {
		mark_gpu_rec_dirty(int32_t(&r - recs_.data()));
	}
}

void BeltLinesDrawNative::removal(uint64_t uid, int64_t u, int32_t from_line) {
	ItemRec *r = find_rec(uid);
	if (!r || r->hist.empty()) {
		return;
	}
	const Entry &l = r->hist.back();
	if (l.from == u && l.blk >= 0) {
		return; // another line took it on this tick (a hand-over), already written
	}
	if (resync_prune_ && from_line >= 0 && l.blk >= 0 && size_t(l.blk) < blocks_.size() &&
			blocks_[size_t(l.blk)].line != from_line) {
		return; // item is currently on another line (e.g. after cross-line relabel swap)
	}
	add_entry(*r, u, -1, 0, r->kind, r->stack);
}

// A partial rewind can leave an earlier history interval on a retired block
// even when the newest interval belongs to an unaffected line. Detach such
// intervals before reusing a slot. Preserve their start times so a preceding
// motion segment cannot extend across the gap.
void BeltLinesDrawNative::detach_retired_blocks() {
	const bool legacy = gpu_legacy_on();
	auto clean_rec = [&](size_t i) {
		ItemRec &r = recs_[i];
		if (!r.live) {
			return;
		}
		bool changed = false;
		for (size_t k = 0; k < r.hist.size(); ++k) {
			Entry &e = r.hist[k];
			if (e.blk >= 0 && !blocks_[size_t(e.blk)].live) {
				e.blk = -1;
				e.off = 0;
				changed = true;
			}
		}
		if (changed) {
			r.mod_seq = next_mod_seq_++;
			rec_update_line_index(int32_t(i));
			if (legacy) {
				mark_gpu_rec_dirty(int32_t(i));
			}
		}
	};
	if (retired_all_pending_) {
		for (size_t i = 0; i < recs_.size(); ++i) {
			clean_rec(i);
		}
	} else {
		tmp_rec_work_.clear();
		for (int32_t li : retired_relay_lines_) {
			if (li >= 0 && size_t(li) < line_recs_.size()) {
				const auto &vec = line_recs_[size_t(li)];
				tmp_rec_work_.insert(tmp_rec_work_.end(), vec.begin(), vec.end());
			}
		}
		for (int32_t ri : cross_line_recs_) {
			tmp_rec_work_.push_back(ri);
		}
		for (int32_t ri : tmp_rec_work_) {
			if (ri >= 0 && size_t(ri) < recs_.size()) {
				clean_rec(size_t(ri));
			}
		}
	}
	for (int32_t li : retired_relay_lines_) {
		if (li >= 0 && size_t(li) < retired_line_flag_.size()) {
			retired_line_flag_[size_t(li)] = 0;
		}
	}
	retired_relay_lines_.clear();
	retired_all_pending_ = false;
}

int32_t BeltLinesDrawNative::new_block(int32_t line, int64_t u, int32_t place) {
	int32_t i;
	if (retired_pending_) {
		detach_retired_blocks();
		retired_pending_ = false;
	}
	if (!blk_free_.empty()) {
		i = blk_free_.back();
		blk_free_.pop_back();
	} else {
		i = int32_t(blocks_.size());
		blocks_.emplace_back();
	}
	DBlock &b = blocks_[i];
	b.live = true;
	b.blk_gen = next_blk_gen_++;
	b.mod_seq = next_mod_seq_++;
	live_blocks_count_++;
	b.line = -1;
	b.line_pos = -1;
	block_set_line_index(i, line);
	bump_line_gen(line);
	b.born = u;
	b.dead = -1;
	b.seen = u;
	b.moving = false;
	b.kf.clear();
	b.kf.push_back({ u, place, 0 });
	b.gpu_slot = -1;
	b.gpu_ref_cnt = 0;
	b.gpu_gen++;
	b.gpu_packed_t = INT64_MIN;
	b.gpu_smooth_until = INT64_MIN;
	b.gpu_hold_start = -1.0e30;
	b.gpu_long = 0;
	b.gpu_dead_queued = 0;
	b.gpu_smooth_queued = 0;
	st_blocks_++;
	st_kf_++;
	if (gpu_legacy_on()) {
		mark_gpu_blk_dirty(i);
	}
	return i;
}

void BeltLinesDrawNative::retire(int32_t blk, int64_t u) {
	if (blk < 0 || blk >= int32_t(blocks_.size())) {
		return;
	}
	DBlock &b = blocks_[blk];
	if (b.dead < 0) {
		b.dead = u;
		b.mod_seq = next_mod_seq_++;
		bump_line_gen(b.line);
		if (gpu_legacy_on()) {
			mark_gpu_blk_dirty(blk);
		}
	}
	b.moving = false;
}

int32_t BeltLinesDrawNative::place_at(const DBlock &b, int64_t t) const {
	if (b.kf.empty()) {
		return 0;
	}
	size_t i = b.kf.size() - 1;
	while (i > 0 && b.kf[i].t > t) {
		--i;
	}
	const KF &f = b.kf[i];
	if (t <= f.t) {
		return f.p;
	}
	return f.p + f.v * int32_t(t - f.t);
}

float BeltLinesDrawNative::block_place(const DBlock &b, int64_t t) const {
	return float(place_at(b, t));
}

void BeltLinesDrawNative::kf_update(int32_t blk, int64_t u, int32_t place) {
	DBlock &b = blocks_[blk];
	b.seen = u;
	if (place_at(b, u) != place) {
		const int32_t prev = place_at(b, u - 1);
		if (!b.kf.empty() && b.kf.back().t == u) {
			b.kf.back().p = place;
			b.kf.back().v = place - prev;
		} else {
			b.kf.push_back({ u, place, place - prev });
		}
		st_kf_++;
		b.mod_seq = next_mod_seq_++;
		bump_line_gen(b.line);
		if (gpu_legacy_on()) {
			mark_gpu_blk_dirty(blk);
		}
	}
	const bool mv = b.kf.back().v != 0;
	if (mv && !b.moving) {
		moving_.push_back(blk);
	}
	b.moving = mv;
}

void BeltLinesDrawNative::end_tick(int64_t u) {
	// A block that was moving and whose line had no change this tick stood still on it.
	size_t w = 0;
	for (size_t i = 0; i < moving_.size(); ++i) {
		const int32_t d = moving_[i];
		DBlock &b = blocks_[d];
		if (!b.live || b.dead >= 0 || !b.moving) {
			b.moving = false;
			continue;
		}
		if (b.seen != u) {
			const int32_t p = place_at(b, u - 1);
			if (place_at(b, u) != p) {
				b.kf.push_back({ u, p, 0 });
				st_kf_++;
				b.mod_seq = next_mod_seq_++;
				bump_line_gen(b.line);
				if (gpu_legacy_on()) {
					mark_gpu_blk_dirty(d);
				}
			}
			b.moving = false;
			continue;
		}
		moving_[w++] = d;
	}
	moving_.resize(w);
}

void BeltLinesDrawNative::truncate_after(int64_t r) {
	for (size_t i = 0; i < blocks_.size(); ++i) {
		DBlock &b = blocks_[i];
		if (!b.live) {
			continue;
		}
		if (b.born > r) {
			if (gpu_legacy_on()) {
				gpu_defer_free_blk_slot(int32_t(i));
			}
			b.live = false;
			live_blocks_count_--;
			b.kf.clear();
			b.gpu_ref_cnt = 0;
			b.gpu_gen++;
			b.gpu_smooth_until = INT64_MIN;
			b.gpu_hold_start = -1.0e30;
			b.gpu_long = 0;
			b.gpu_dead_queued = 0;
			b.gpu_smooth_queued = 0;
			bump_line_gen(b.line);
			block_set_line_index(int32_t(i), -1);
			retired_pending_ = true;
			retired_all_pending_ = true;
			blk_free_.push_back(int32_t(i));
			continue;
		}
		bool bchg = false;
		while (b.kf.size() > 1 && b.kf.back().t > r) {
			b.kf.pop_back();
			bchg = true;
		}
		if (b.dead > r) {
			b.dead = -1;
			bchg = true;
		}
		if (bchg) {
			b.mod_seq = next_mod_seq_++;
			bump_line_gen(b.line);
			if (gpu_legacy_on()) {
				mark_gpu_blk_dirty(int32_t(i));
			}
		}
		b.moving = false;
	}
	moving_.clear();
	for (size_t i = 0; i < blocks_.size(); ++i) {
		DBlock &b = blocks_[i];
		if (b.live && b.dead < 0 && !b.kf.empty() && b.kf.back().v != 0) {
			b.moving = true;
			moving_.push_back(int32_t(i));
		}
	}
	undo_relabels_after(r, nullptr);
	for (size_t i = 0; i < recs_.size(); ++i) {
		ItemRec &rc = recs_[i];
		if (!rc.live) {
			continue;
		}
		bool rchg = false;
		while (!rc.hist.empty() && rc.hist.back().from > r) {
			rc.hist.pop_back();
			hist_writes_++;
			rchg = true;
		}
		if (rc.hist.empty()) {
			if (gpu_legacy_on()) {
				gpu_free_rec_slots(int32_t(i));
			}
			bump_line_gen(rc.idx_line);
			rec_remove_line_index(int32_t(i));
			rc.live = false;
			live_recs_count_--;
			by_uid_.erase(rc.uid);
			rec_free_.push_back(int32_t(i));
		} else if (rchg) {
			rc.kind = rc.hist.back().kind;
			rc.stack = rc.hist.back().stack;
			rc.mod_seq = next_mod_seq_++;
			rec_update_line_index(int32_t(i));
			bump_line_gen(rc.idx_line);
			if (gpu_legacy_on()) {
				mark_gpu_rec_dirty(int32_t(i));
			}
		}
	}
	for (Mirror &m : mirrors_) {
		m.valid = false;
		m.groups.clear();
	}
	cons_lines_.clear();
	cons_line_flag_.assign(cons_line_flag_.size(), 0);
}

// (--belt-v2-resync=touched) truncate_after for the lines marked in `relay` only: their blocks' keyframes and their
// items' entries after r go, their mirrors are made again; every other line's records stay as they are. Their moving
// blocks wait in s_kept_moving_ (end_tick must not stop them while the forward pass replays only the marked lines).
void BeltLinesDrawNative::truncate_lines(int64_t r, const std::vector<uint8_t> &relay) {
	auto marked = [&](int32_t blk) {
		if (blk < 0 || size_t(blk) >= blocks_.size()) {
			return false;
		}
		const int32_t li = blocks_[size_t(blk)].line;
		return li >= 0 && size_t(li) < relay.size() && relay[size_t(li)] != 0;
	};
	tmp_blk_work_.clear();
	for (size_t li = 0; li < relay.size() && li < line_blks_.size(); ++li) {
		if (relay[li]) {
			const auto &vec = line_blks_[li];
			tmp_blk_work_.insert(tmp_blk_work_.end(), vec.begin(), vec.end());
		}
	}
	for (int32_t bi : tmp_blk_work_) {
		DBlock &b = blocks_[size_t(bi)];
		if (!b.live) {
			continue;
		}
		const int32_t bline = b.line;
		if (b.born > r) {
			if (gpu_legacy_on()) {
				gpu_defer_free_blk_slot(bi);
			}
			b.live = false;
			live_blocks_count_--;
			b.kf.clear();
			b.gpu_ref_cnt = 0;
			b.gpu_gen++;
			b.gpu_smooth_until = INT64_MIN;
			b.gpu_hold_start = -1.0e30;
			b.gpu_long = 0;
			b.gpu_dead_queued = 0;
			b.gpu_smooth_queued = 0;
			bump_line_gen(bline);
			mark_retired_line(bline);
			block_set_line_index(bi, -1);
			retired_pending_ = true;
			blk_free_.push_back(bi);
			continue;
		}
		bool bchg = false;
		while (b.kf.size() > 1 && b.kf.back().t > r) {
			b.kf.pop_back();
			bchg = true;
		}
		if (b.dead > r) {
			b.dead = -1;
			bchg = true;
		}
		if (bchg) {
			b.mod_seq = next_mod_seq_++;
			bump_line_gen(bline);
			if (gpu_legacy_on()) {
				mark_gpu_blk_dirty(bi);
			}
		}
		b.moving = false;
	}
	s_kept_moving_.clear();
	for (int32_t d : moving_) {
		const DBlock &b = blocks_[size_t(d)];
		if (b.live && b.moving && !marked(d)) {
			s_kept_moving_.push_back(d);
		}
	}
	moving_.clear();
	for (int32_t bi : tmp_blk_work_) {
		DBlock &b = blocks_[size_t(bi)];
		if (b.live && b.dead < 0 && !b.kf.empty() && b.kf.back().v != 0) {
			b.moving = true;
			moving_.push_back(bi);
		}
	}
	undo_relabels_after(r, &relay);
	tmp_rec_work_.clear();
	for (size_t li = 0; li < relay.size() && li < line_recs_.size(); ++li) {
		if (relay[li]) {
			const auto &vec = line_recs_[li];
			tmp_rec_work_.insert(tmp_rec_work_.end(), vec.begin(), vec.end());
		}
	}
	for (int32_t ri : tmp_rec_work_) {
		ItemRec &rc = recs_[size_t(ri)];
		if (!rc.live || rc.hist.empty() || rc.hist.back().from <= r) {
			continue;
		}
		bool rchg = false;
		while (!rc.hist.empty() && rc.hist.back().from > r) {
			rc.hist.pop_back();
			hist_writes_++;
			rchg = true;
		}
		if (rc.hist.empty()) {
			if (gpu_legacy_on()) {
				gpu_free_rec_slots(ri);
			}
			bump_line_gen(rc.idx_line);
			rec_remove_line_index(ri);
			rc.live = false;
			live_recs_count_--;
			by_uid_.erase(rc.uid);
			rec_free_.push_back(ri);
		} else if (rchg) {
			rc.kind = rc.hist.back().kind;
			rc.stack = rc.hist.back().stack;
			rc.mod_seq = next_mod_seq_++;
			const int32_t prev_line = rc.idx_line;
			rec_update_line_index(ri);
			bump_line_gen(prev_line);
			bump_line_gen(rc.idx_line);
			if (gpu_legacy_on()) {
				mark_gpu_rec_dirty(ri);
			}
		}
	}
	for (size_t li = 0; li < mirrors_.size() && li < relay.size(); ++li) {
		if (relay[li]) {
			mirrors_[li].valid = false;
			mirrors_[li].groups.clear();
		}
	}
}

// ------------------------------------------------------------------ one line at one tick

bool BeltLinesDrawNative::slow_path(int32_t li, int64_t u, int32_t head, int32_t size, bool removals) {
	if (!line_at_(li, u, s_items_, s_places_, s_blocks_)) {
		return false;
	}
	st_slow_++;
	Mirror &M = mirrors_[li];
	// What the line had: each draw block's group (by its first draw block), its delta and since.
	using Old = SlowOld;
	slow_old_.clear();
	std::vector<Old> &old = slow_old_;
	for (const Group &g : M.groups) {
		for (const Seg &s : g.segs) {
			old.push_back({ s.blk, g.segs.front().blk, s.delta, s.since });
		}
	}
	const bool fast = fast_slow_;
	if (fast) {
		for (size_t i = old.size(); i-- > 0;) { // (backwards: the first of a block's entries wins, as the search's)
			if (old[i].blk >= 0 && size_t(old[i].blk) < blocks_.size()) {
				blocks_[old[i].blk].oldi = int32_t(i);
			}
		}
	}
	auto old_of = [&](int32_t blk) -> const Old * {
		if (fast) {
			if (blk < 0 || size_t(blk) >= blocks_.size()) {
				return nullptr;
			}
			const int32_t i = blocks_[blk].oldi;
			return i >= 0 && size_t(i) < old.size() && old[i].blk == blk ? &old[i] : nullptr;
		}
		for (const Old &o : old) {
			if (o.blk == blk) {
				return &o;
			}
		}
		return nullptr;
	};
	auto find_or_reuse_rec = [&](const Item &it) -> int32_t {
		if (resync_cur_stamp_ != 0 && by_uid_.find(it.uid) == by_uid_.end() &&
				li >= 0 && size_t(li) < line_recs_.size()) {
			for (int32_t cand : line_recs_[size_t(li)]) {
				if (cand < 0 || size_t(cand) >= recs_.size()) {
					continue;
				}
				ItemRec &rc = recs_[size_t(cand)];
				if (!rc.live || rc.resync_seen == resync_cur_stamp_) {
					continue;
				}
				if (rc.prev_uid == it.uid && rc.uid_from > u && rc.kind == it.kind && rc.stack == it.stack) {
					const uint64_t old_uid = rc.uid;
					auto fit = by_uid_.find(old_uid);
					if (fit != by_uid_.end() && fit->second == cand) {
						by_uid_.erase(fit);
					}
					rc.uid = it.uid;
					rc.prev_uid = 0;
					rc.uid_from = INT64_MIN;
					by_uid_[it.uid] = cand;
					rc.mod_seq = next_mod_seq_++;
					bump_line_gen(li);
					for (auto dit = rl_done_.begin(); dit != rl_done_.end();) {
						if (dit->first > u) {
							auto &vec = dit->second;
							vec.erase(std::remove_if(vec.begin(), vec.end(), [&](const DoneRelabel &dr) {
								return dr.a == old_uid || dr.b == old_uid || dr.a == it.uid || dr.b == it.uid;
							}), vec.end());
							dit = vec.empty() ? rl_done_.erase(dit) : std::next(dit);
						} else {
							++dit;
						}
					}
					return cand;
				}
			}
		}
		return rec_of(it.uid, it.kind, it.stack);
	};
	const size_t n = s_items_.size();
	slow_recix_.resize(n);
	std::vector<int32_t> &recix = slow_recix_;
	if (fast) {
		// the records from the line's last slow path where the items are the same (front pops shift them)
		size_t j = 0;
		const size_t hn = M.uids.size();
		if (n > 0) {
			while (j < hn && j < 64 && M.uids[j] != s_items_[0].uid) {
				j++;
			}
			if (j >= hn || M.uids[j] != s_items_[0].uid) {
				j = 0;
			}
		}
		for (size_t k = 0; k < n; ++k) {
			const Item &it = s_items_[k];
			int32_t ix = -1;
			for (size_t q = j; q < hn && q < j + 4; ++q) {
				if (M.uids[q] == it.uid) {
					const int32_t c = M.recs[q];
					if (c >= 0 && size_t(c) < recs_.size() && recs_[c].live && recs_[c].uid == it.uid) {
						ix = c;
						j = q + 1;
					}
					break;
				}
			}
			if (ix >= 0) {
				recix[k] = ix;
			} else {
				recix[k] = find_or_reuse_rec(it);
			}
		}
	} else {
		for (size_t k = 0; k < n; ++k) {
			recix[k] = find_or_reuse_rec(s_items_[k]);
		}
	}
	if (resync_cur_stamp_ != 0) {
		for (size_t k = 0; k < n; ++k) {
			recs_[recix[k]].resync_seen = resync_cur_stamp_;
		}
	}
	// Runs: neighbours in one engine block, in the same live draw block of this line at the same place.
	using Run = SlowRun;
	slow_runs_.clear();
	std::vector<Run> &runs = slow_runs_;
	for (size_t bi = 0; bi < s_blocks_.size(); ++bi) {
		const Block &B = s_blocks_[bi];
		for (int32_t k = B.start; k < B.start + B.count; ++k) {
			const ItemRec &r = recs_[recix[k]];
			int32_t blk = -1, P = 0;
			if (!r.hist.empty()) {
				const Entry &e = r.hist.back();
				if (e.blk >= 0 && blocks_[e.blk].live && blocks_[e.blk].line == li && blocks_[e.blk].dead < 0) {
					blk = e.blk;
					P = s_places_[k] - e.off;
				}
			}
			// (items in no draw block of this line yet: one run of their own per engine block)
			if (!runs.empty() && runs.back().eb == int32_t(bi) && runs.back().blk == blk && (blk < 0 || runs.back().P == P)) {
				runs.back().count++;
			} else {
				runs.push_back({ int32_t(bi), k, 1, blk, P });
			}
		}
	}
	// A draw block in several runs stays with the longest (a split: the bigger part keeps it).
	for (Run &r : runs) {
		if (r.blk >= 0) {
			blocks_[r.blk].mark = -1;
		}
	}
	for (size_t i = 0; i < runs.size(); ++i) {
		Run &r = runs[i];
		if (r.blk < 0) {
			continue;
		}
		int32_t &m = blocks_[r.blk].mark;
		if (m < 0 || runs[m].count < r.count) {
			m = int32_t(i);
		}
	}
	slow_kept_.clear();
	std::vector<int32_t> &kept = slow_kept_;
	Group cur_g;
	slow_groups_.clear();
	std::vector<Group> &groups = slow_groups_;
	int32_t cur_eb = -1;
	int32_t P0 = 0;
	for (size_t i = 0; i < runs.size(); ++i) {
		Run &r = runs[i];
		int32_t blk = r.blk;
		int32_t P = r.P;
		if (blk >= 0 && blocks_[blk].mark == int32_t(i)) {
			kf_update(blk, u, P);
			kept.push_back(blk);
			if (fast) {
				blocks_[blk].kept = stamp_ + 1;
			}
			for (int32_t k = r.start; k < r.start + r.count; ++k) {
				ItemRec &rc = recs_[recix[k]];
				const Item &it = s_items_[size_t(k)];
				const int32_t off = s_places_[size_t(k)] - P;
				if (rc.hist.empty() || rc.hist.back().blk != blk || rc.hist.back().off != off ||
						rc.hist.back().kind != it.kind || rc.hist.back().stack != it.stack) {
					add_entry(rc, u, blk, off, it.kind, it.stack);
				}
			}
		} else {
			P = s_places_[r.start];
			blk = new_block(li, u, P);
			for (int32_t k = r.start; k < r.start + r.count; ++k) {
				add_entry(recs_[recix[k]], u, blk, s_places_[k] - P, s_items_[size_t(k)].kind, s_items_[size_t(k)].stack);
			}
		}
		if (r.eb != cur_eb) {
			if (cur_eb >= 0) {
				groups.push_back(std::move(cur_g));
			}
			cur_g = Group();
			cur_eb = r.eb;
			P0 = P;
		}
		Seg g;
		g.count = r.count;
		g.blk = blk;
		g.lead_off = s_places_[r.start] - P;
		g.delta = P - P0;
		g.since = u;
		if (!cur_g.segs.empty()) {
			// moving with the group's first draw block since before? (the same group then, the same distance)
			const Old *a = old_of(blk), *b = old_of(cur_g.segs.front().blk);
			if (a && b && a->first == b->first && a->delta - b->delta == g.delta) {
				g.since = std::max(a->since, b->since);
			}
		}
		cur_g.count += r.count;
		cur_g.segs.push_back(g);
	}
	if (cur_eb >= 0) {
		groups.push_back(std::move(cur_g));
	}
	if (fast) {
		const uint32_t ks = stamp_ + 1;
		for (const Old &o : old) {
			if (o.blk >= 0 && size_t(o.blk) < blocks_.size()) {
				blocks_[o.blk].oldi = -1;
			}
		}
		for (const Old &o : old) {
			const bool k = o.blk >= 0 && size_t(o.blk) < blocks_.size() && blocks_[o.blk].kept == ks;
			if (!k) {
				retire(o.blk, u);
			}
		}
	} else {
		for (const Old &o : old) {
			if (std::find(kept.begin(), kept.end(), o.blk) == kept.end()) {
				retire(o.blk, u);
			}
		}
	}
	if (fast && removals && line_at_(li, u - 1, s_oitems_, s_oplaces_, s_oblocks_)) {
		// items gone: the old list walked beside the new (an item still there is mostly just ahead of the last found),
		// else its record's stamp says whether it is on the line now
		const uint32_t st = ++stamp_;
		for (size_t k = 0; k < n; ++k) {
			recs_[recix[k]].stamp = st;
		}
		size_t p = 0;
		for (const Item &it : s_oitems_) {
			bool there = false;
			for (size_t q = p; q < n && q < p + 4; ++q) {
				if (s_items_[q].uid == it.uid) {
					there = true;
					p = q + 1;
					break;
				}
			}
			if (!there) {
				auto f = by_uid_.find(it.uid);
				there = f != by_uid_.end() && recs_[f->second].stamp == st;
			}
			if (!there) {
				removal(it.uid, u, li);
			}
		}
	} else if (fast) {
		++stamp_;
	} else if (removals && line_at_(li, u - 1, s_oitems_, s_oplaces_, s_oblocks_)) {
		std::unordered_set<uint64_t> now;
		now.reserve(n * 2);
		for (const Item &it : s_items_) {
			now.insert(it.uid);
		}
		for (const Item &it : s_oitems_) {
			if (!now.count(it.uid)) {
				removal(it.uid, u, li);
			}
		}
	}
	M.valid = true;
	M.ehead = head;
	M.esize = size;
	M.groups.swap(groups);
	if (li >= 0) {
		bool need_cons = false;
		for (const Group &g : M.groups) {
			if (g.segs.size() >= 2) {
				need_cons = true;
				break;
			}
		}
		if (need_cons) {
			if (size_t(li) >= cons_line_flag_.size()) {
				cons_line_flag_.resize(size_t(li) + 1, 0);
			}
			if (!cons_line_flag_[size_t(li)]) {
				cons_line_flag_[size_t(li)] = 1;
				cons_lines_.push_back(li);
			}
		}
	}
	if (fast) {
		M.uids.resize(n);
		M.recs.resize(n);
		for (size_t k = 0; k < n; ++k) {
			M.uids[k] = s_items_[k].uid;
			M.recs[k] = recix[k];
		}
	}
	return true;
}

bool BeltLinesDrawNative::cheap_path(const Snap &S, int64_t u) {
	Mirror &M = mirrors_[S.li];
	if (!M.valid || S.rebuilt || S.gap_old) {
		st_why_[1]++;
		return false;
	}
	const int32_t k = S.head - M.ehead;
	if (k < 0 || S.size < M.esize || S.src_n < S.size) {
		st_why_[2]++;
		return false;
	}
	if (resync_prune_ && k > 0 && eng_) {
		const Engine::TickUndo *U = eng_->undo_at(u);
		if (U && !U->relabels.empty()) {
			st_why_[10]++;
			return false;
		}
	}
	// The shape first (nothing written unless it fits): front pops, the same engine blocks, items handed on at
	// the back (joined to the last block, or blocks of their own).
	size_t first = 0;
	int32_t kk = k, first_cut = 0;
	while (kk > 0 && first < M.groups.size()) {
		if (M.groups[first].count <= kk) {
			kk -= M.groups[first].count;
			first++;
		} else {
			first_cut = kk;
			kk = 0;
		}
	}
	if (kk > 0) {
		st_why_[3]++;
		return false;
	}
	const size_t m = M.groups.size() - first;
	if (S.blocks.size() < m) {
		st_why_[4]++;
		return false;
	}
	int32_t idx = S.head;
	for (size_t i = 0; i < m; ++i) {
		const Block &B = S.blocks[i];
		const int32_t cnt = M.groups[first + i].count - (i == 0 ? first_cut : 0);
		if (B.start != idx) {
			st_why_[5]++;
			return false;
		}
		if (B.count != cnt && (i + 1 != m || B.count < cnt || idx + cnt != M.esize)) {
			st_why_[6]++;
			return false;
		}
		idx += B.count;
	}
	for (size_t i = m; i < S.blocks.size(); ++i) {
		const Block &B = S.blocks[i];
		if (B.start != idx || B.start < M.esize) {
			st_why_[7]++;
			return false;
		}
		idx += B.count;
	}
	if (idx != S.size) {
		st_why_[8]++;
		return false;
	}
	// the first group's new first run after the pops, and its new lead's offset
	size_t seg0 = 0;
	int32_t cut = first_cut, new_lead_off = 0;
	if (first_cut > 0) {
		const Group &g = M.groups[first];
		while (seg0 < g.segs.size() && g.segs[seg0].count <= cut) {
			cut -= g.segs[seg0].count;
			seg0++;
		}
		ItemRec *r = find_rec(S.src[S.head].uid);
		if (seg0 >= g.segs.size() || !r || r->hist.empty() || r->hist.back().blk != g.segs[seg0].blk) {
			st_why_[9]++;
			return false;
		}
		new_lead_off = r->hist.back().off;
	}
	st_cheap_++;
	for (int32_t j = M.ehead; j < S.head; ++j) {
		removal(S.src[j].uid, u, S.li);
	}
	for (size_t i = 0; i < first; ++i) {
		for (const Seg &s : M.groups[i].segs) {
			retire(s.blk, u);
		}
	}
	if (first > 0) {
		M.groups.erase(M.groups.begin(), M.groups.begin() + first);
	}
	std::vector<Group> &groups = M.groups;
	if (first_cut > 0) {
		Group &g = groups[0];
		for (size_t s = 0; s < seg0; ++s) {
			retire(g.segs[s].blk, u);
		}
		g.segs.erase(g.segs.begin(), g.segs.begin() + seg0);
		g.count -= first_cut;
		g.segs[0].count -= cut;
		g.segs[0].lead_off = new_lead_off;
		const int32_t d0 = g.segs[0].delta;
		for (Seg &s : g.segs) {
			s.delta -= d0;
		}
	}
	for (size_t i = 0; i < m; ++i) {
		const Block &B = S.blocks[i];
		Group &g = groups[i];
		const int32_t P0 = B.place - g.segs[0].lead_off;
		for (const Seg &s : g.segs) {
			kf_update(s.blk, u, P0 + s.delta);
		}
		if (B.count > g.count) {
			// items joined at the back: places from the block's end back
			Seg &last = g.segs.back();
			const int32_t P = P0 + last.delta;
			int32_t p = B.place + B.extent;
			for (int32_t j = B.start + B.count - 1; j >= B.start + g.count; --j) {
				const Item &it = S.src[j];
				add_entry(recs_[rec_of(it.uid, it.kind, it.stack)], u, last.blk, p - P, it.kind, it.stack);
				p -= it.gap;
			}
			last.count += B.count - g.count;
			g.count = B.count;
		}
	}
	for (size_t i = m; i < S.blocks.size(); ++i) {
		const Block &B = S.blocks[i];
		const int32_t d = new_block(S.li, u, B.place);
		int32_t p = B.place;
		for (int32_t j = B.start; j < B.start + B.count; ++j) {
			const Item &it = S.src[j];
			if (j > B.start) {
				p += it.gap;
			}
			add_entry(recs_[rec_of(it.uid, it.kind, it.stack)], u, d, p - B.place, it.kind, it.stack);
		}
		Group g;
		g.count = B.count;
		Seg s;
		s.count = B.count;
		s.blk = d;
		s.since = u;
		g.segs.push_back(s);
		groups.push_back(std::move(g));
	}
	M.ehead = S.head;
	M.esize = S.size;
	return true;
}

void BeltLinesDrawNative::consolidate(int64_t t0) {
	// Draw blocks that have moved as one engine block since before the drawn clock become one: the smaller
	// ones' items written into the biggest, from t0 - 1 (both drew the same places from their join on).
	const int64_t from = t0 - 1;
	size_t w = 0;
	for (size_t idx = 0; idx < cons_lines_.size(); ++idx) {
		const int32_t li = cons_lines_[idx];
		if (size_t(li) < mirrors_.size() && size_t(li) < eng_->lines.size()) {
			consolidate_line(size_t(li), from);
			bool still = false;
			if (mirrors_[size_t(li)].valid) {
				for (const Group &g : mirrors_[size_t(li)].groups) {
					if (g.segs.size() >= 2) {
						still = true;
						break;
					}
				}
			}
			if (still) {
				cons_lines_[w++] = li;
			} else if (li >= 0 && size_t(li) < cons_line_flag_.size()) {
				cons_line_flag_[size_t(li)] = 0;
			}
		} else if (li >= 0 && size_t(li) < cons_line_flag_.size()) {
			cons_line_flag_[size_t(li)] = 0;
		}
	}
	cons_lines_.resize(w);
}

void BeltLinesDrawNative::consolidate_line(size_t li, int64_t from) {
	{
		Mirror &M = mirrors_[li];
		const Line &L = eng_->lines[li];
		if (!M.valid || L.head != M.ehead || int32_t(L.items.size()) != M.esize) {
			return;
		}
		int32_t idx = L.head;
		for (Group &g : M.groups) {
			const int32_t gstart = idx;
			idx += g.count;
			if (g.segs.size() < 2) {
				continue;
			}
			bool ready = true;
			size_t keep = 0;
			for (size_t s = 0; s < g.segs.size(); ++s) {
				ready = ready && g.segs[s].since < from;
				if (g.segs[s].count > g.segs[keep].count) {
					keep = s;
				}
			}
			if (!ready) {
				continue;
			}
			// every item still where the mirror says (else leave it to the next capture)
			bool ok = true;
			int32_t j = gstart;
			for (const Seg &s : g.segs) {
				for (int32_t c = 0; c < s.count && ok; ++c, ++j) {
					auto it = by_uid_.find(L.items[j].uid);
					const ItemRec *r = it != by_uid_.end() ? &recs_[it->second] : nullptr;
					ok = r && !r->hist.empty() && r->hist.back().blk == s.blk && r->hist.back().from <= from;
				}
			}
			if (!ok) {
				continue;
			}
			const Seg K = g.segs[keep];
			j = gstart;
			for (size_t s = 0; s < g.segs.size(); ++s) {
				const Seg &sg = g.segs[s];
				if (s == keep) {
					j += sg.count;
					continue;
				}
				const int32_t shift = sg.delta - K.delta;
				for (int32_t c = 0; c < sg.count; ++c, ++j) {
					ItemRec &r = recs_[by_uid_[L.items[j].uid]];
					const Entry &cur = r.hist.back();
					add_entry(r, from, K.blk, cur.off + shift, cur.kind, cur.stack, true);
				}
				retire(sg.blk, from);
			}
			Seg one;
			one.count = g.count;
			one.blk = K.blk;
			one.lead_off = g.segs[0].lead_off + g.segs[0].delta - K.delta;
			one.delta = 0;
			one.since = from;
			g.segs.assign(1, one);
		}
	}
}

// ------------------------------------------------------------------ capture

int BeltLinesDrawNative::capture() {
	if (!eng_ && !pend_attach_has_.load(std::memory_order_acquire)) {
		return 0;
	}
	if (engine_.is_valid() && engine_->busy()) {
		if (async_skip_) {
			st_skipped_++;
			return 0; // (--belt-v2-async) the worker brings the tables up itself once its update is observed
		}
		engine_->wait();
	}
	std::unique_lock<std::mutex> lk(tables_mx_, std::defer_lock);
	if (capture_skip_ && async_skip_) {
		// (--belt-v2-capture-skip) the main thread never waits for the tables: a pool frame evaluating (a join's first, ~1 s) or
		// the worker holding them keeps them, and the capture is made by the worker or by the next frame
		if (!lk.try_lock()) {
			st_skipped_++;
			return 0;
		}
	} else {
		lk.lock();
	}
	if (pend_attach_has_.load(std::memory_order_acquire)) {
		bool target_busy = false;
		{
			std::lock_guard<std::mutex> al(pend_attach_mx_);
			target_busy = pend_attach_eng_.is_valid() && pend_attach_eng_->busy();
		}
		if (!target_busy) {
			finish_pending_attach_locked();
		}
	}
	if (!eng_) {
		return 0;
	}
	apply_pending_locked();
	const Engine &E = *eng_;
	const bool snap_active = snap_on();
	const int64_t cap0 = cap_tick_.load(std::memory_order_acquire), rs0 = st_resync_;
	if (capture_skip_ && cap0 != INT64_MIN && cap0 == E.tick() && seen_ticks_ == E.stats.ticks &&
			seen_rewound_ == E.stats.rewound_ticks && seen_lines_ == E.lines.size() &&
			seen_patches_ == E.stats.patches && !geo_dirty_.load(std::memory_order_acquire) &&
			!geo_keys_pend_.load(std::memory_order_acquire) && geo_epoch_seen_ == E.geo_epoch() &&
			geo_seq_ == E.piece_seq() && geo_pieces_ == E.pieces.size() && mark_seq_ == E.mark_seq() &&
			(snap_active ? (published_snap_ready_ && geo_gen_ == published_geo_gen_) : (!index_on_ || index_ok_))) {
		return 0;
	}
	const uint64_t hw0 = hist_writes_;
	const size_t b0 = blocks_.size();
	if (index_on_ && !snap_active) {
		prune_all();
		index_ok_ = false;
	}
	const int n = capture_impl();
	index_after(hw0, cap0, rs0, b0);
	if (engine_.is_valid() && engine_->hash_log_) {
		engine_->hash_note('c', E.tick(), E.canon_hash(), tables_hash()); // (v2-worker-cost: parity runs)
	}
	return n;
}

bool BeltLinesDrawNative::needs_capture() {
	if (!eng_) {
		return false;
	}
	if (engine_.is_valid() && engine_->busy()) {
		return false;
	}
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock()) {
		return false;
	}
	if (pend_n_.load(std::memory_order_acquire) > 0) {
		return true;
	}
	const Engine &E = *eng_;
	const bool snap_active = snap_on();
	const int64_t cap0 = cap_tick_.load(std::memory_order_acquire);
	if (cap0 != INT64_MIN && cap0 == E.tick() && seen_ticks_ == E.stats.ticks &&
			seen_rewound_ == E.stats.rewound_ticks && seen_lines_ == E.lines.size() &&
			seen_patches_ == E.stats.patches && !geo_dirty_.load(std::memory_order_acquire) &&
			!geo_keys_pend_.load(std::memory_order_acquire) && geo_epoch_seen_ == E.geo_epoch() &&
			geo_seq_ == E.piece_seq() && geo_pieces_ == E.pieces.size() && mark_seq_ == E.mark_seq() &&
			(snap_active ? (published_snap_ready_ && geo_gen_ == published_geo_gen_) : (!index_on_ || index_ok_))) {
		return false;
	}
	return true;
}

int BeltLinesDrawNative::capture_from(const BeltLinesNative *who) {
	// (on the engine's worker, BeltLinesNative::set_capture) only for the engine these tables draw
	bool allow_pending = false;
	if (pend_attach_has_.load(std::memory_order_acquire)) {
		std::lock_guard<std::mutex> al(pend_attach_mx_);
		allow_pending = pend_attach_has_.load(std::memory_order_relaxed) && pend_attach_eng_.ptr() == who;
	}
	if (!allow_pending && (!eng_ || engine_.ptr() != who)) {
		return 0;
	}
	std::unique_lock<std::mutex> lk(tables_mx_);
	if (pend_attach_has_.load(std::memory_order_acquire)) {
		bool match_who = false;
		{
			std::lock_guard<std::mutex> al(pend_attach_mx_);
			match_who = pend_attach_has_.load(std::memory_order_relaxed) && pend_attach_eng_.ptr() == who;
		}
		if (match_who) {
			finish_pending_attach_locked();
		} else if (!eng_ || engine_.ptr() != who) {
			return 0;
		}
	}
	if (!eng_) {
		return 0;
	}
	apply_pending_locked();
	st_worker_caps_++;
	const bool snap_active = snap_on();
	const uint64_t hw0 = hist_writes_;
	const int64_t cap0 = cap_tick_.load(std::memory_order_acquire), rs0 = st_resync_;
	const size_t b0 = blocks_.size();
	if (index_on_ && !snap_active) {
		prune_all();
		index_ok_ = false; // (a yielded capture lets frames in part way: they scan every record, as before)
	}
	const int n = capture_impl(yield_on_ ? &lk : nullptr);
	index_after(hw0, cap0, rs0, b0);
	return n;
}

int BeltLinesDrawNative::capture_held(const BeltLinesNative *who) {
	if (!eng_ || engine_.ptr() != who) {
		return 0;
	}
	st_worker_caps_++;
	const bool snap_active = snap_on();
	const uint64_t hw0 = hist_writes_;
	const int64_t cap0 = cap_tick_.load(std::memory_order_acquire), rs0 = st_resync_;
	const size_t b0 = blocks_.size();
	if (index_on_ && !snap_active) {
		prune_all();
		index_ok_ = false;
	}
	const int n = capture_impl(nullptr);
	index_after(hw0, cap0, rs0, b0);
	return n;
}

void BeltLinesDrawNative::index_after(uint64_t hw0, int64_t cap0, int64_t rs0, size_t blocks0) {
	if (!index_on_ || !eng_ || snap_on()) {
		return;
	}
	if (index_gen_ == 0 || hist_writes_ != hw0 || cap_tick_.load(std::memory_order_acquire) != cap0 || st_resync_ != rs0 || blocks_.size() != blocks0 ||
			n_lines_ != eng_->lines.size() || lr_off_.empty()) {
		build_index();
	}
	index_ok_ = true;
}

// (--belt-v2-frame-index) frame() prunes only the records it evaluates; the full scan pruned every record every frame,
// and a capture's truncations meet what is left, so every record is pruned to the last frame's t0 before a capture,
// as the full scan left them.
void BeltLinesDrawNative::prune_all() {
	const int64_t t0 = pruned_t0_;
	if (t0 == INT64_MIN) {
		return;
	}
	for (ItemRec &r : recs_) {
		if (!r.live) {
			continue;
		}
		size_t drop = 0;
		while (drop + 1 < r.hist.size() && r.hist[drop + 1].from <= t0 - 1) {
			drop++;
		}
		if (drop > 0) {
			r.hist.erase_front(drop);
		}
	}
}

void BeltLinesDrawNative::build_index() {
	const int64_t t_start = now_us();
	const Engine &E = *eng_;
	const size_t NL = E.lines.size();
	n_lines_ = NL;
	uint64_t key = 1469598103934665603ull;
	auto mix = [&key](uint64_t v) { key = (key ^ v) * 1099511628211ull; };
	mix(uint64_t(NL));
	lp_off_.assign(NL + 1, 0);
	lp_.clear();
	for (size_t li = 0; li < NL; ++li) {
		const Line &L = E.lines[li];
		mix(uint64_t(L.pieces.size()));
		mix(L.pieces.empty() ? 0u : uint64_t(uint32_t(L.pieces.front())));
		lp_off_[li] = int32_t(lp_.size());
		lp_.insert(lp_.end(), L.pieces.begin(), L.pieces.end());
	}
	lp_off_[NL] = int32_t(lp_.size());
	struct_key_ = key;
	// records by line: count, prefix, fill (record order kept within a line)
	lr_off_.assign(NL + 1, 0);
	dead_.clear();
	auto lines_of = [&](const ItemRec &r, int32_t *out) -> int {
		int n = 0;
		for (size_t k = 0; k < r.hist.size(); ++k) {
			const int32_t b = r.hist[k].blk;
			if (b < 0 || size_t(b) >= blocks_.size()) {
				continue;
			}
			const int32_t l = blocks_[size_t(b)].line;
			if (l < 0 || size_t(l) >= NL) {
				continue;
			}
			bool seen = false;
			for (int q = 0; q < n && !seen; ++q) {
				seen = out[q] == l;
			}
			if (!seen) {
				out[n++] = l;
			}
		}
		return n;
	};
	int32_t ls[HISTORY_CAP];
	for (size_t i = 0; i < recs_.size(); ++i) {
		const ItemRec &r = recs_[i];
		if (!r.live || r.hist.empty()) {
			continue;
		}
		if (r.hist.back().blk < 0) {
			dead_.push_back(int32_t(i));
		}
		const int n = lines_of(r, ls);
		for (int q = 0; q < n; ++q) {
			lr_off_[size_t(ls[q]) + 1]++;
		}
	}
	for (size_t li = 0; li < NL; ++li) {
		lr_off_[li + 1] += lr_off_[li];
	}
	lr_.assign(size_t(lr_off_[NL]), 0);
	std::vector<int32_t> at(lr_off_.begin(), lr_off_.end() - 1);
	for (size_t i = 0; i < recs_.size(); ++i) {
		const ItemRec &r = recs_[i];
		if (!r.live || r.hist.empty()) {
			continue;
		}
		const int n = lines_of(r, ls);
		for (int q = 0; q < n; ++q) {
			lr_[size_t(at[size_t(ls[q])]++)] = int32_t(i);
		}
	}
	cons_lines_.clear();
	cons_line_flag_.assign(NL, 0);
	for (size_t li = 0; li < mirrors_.size() && li < NL; ++li) {
		for (const Group &g : mirrors_[li].groups) {
			if (g.segs.size() >= 2) {
				cons_lines_.push_back(int32_t(li));
				cons_line_flag_[li] = 1;
				break;
			}
		}
	}
	index_gen_++;
	st_index_n_++;
	st_index_us_ += now_us() - t_start;
}

int BeltLinesDrawNative::capture_impl(std::unique_lock<std::mutex> *lk) {
	const int64_t t_start = now_us();
	const Engine &E = *eng_;
	const int64_t T = E.tick();
	const int32_t held = E.held();
	line_at_ix_live_ = false;
	line_at_ix_armed_ = line_at_ix_on_;
	struct IxOff {
		bool &live;
		bool &armed;
		~IxOff() {
			live = false;
			armed = false;
		}
	} ix_off{ line_at_ix_live_, line_at_ix_armed_ };
	refresh_geo();
	bool resync = false;
	bool partial = false; // (--belt-v2-resync=touched) only the lines in s_relay_ laid again
	const int64_t cap_old = cap_tick_.load(std::memory_order_acquire);
	int64_t R = cap_old;
	const bool rebuilt = seen_ticks_ < 0 || E.stats.ticks < seen_ticks_ || (E.lines.size() != seen_lines_ && !(E.lines.size() > seen_lines_ && E.stats.patches != seen_patches_)) || cap_old == INT64_MIN
			|| T < cap_old - held;
	if (rebuilt) {
		drawn_key_ok_ = false;
		reset_tables();
		rebuild_geo();
		mirrors_.assign(E.lines.size(), Mirror());
		R = T;
		// (v2-bus-holes) every record laid again from T: nothing is drawn before it (entry_at), so a drawn clock
		// still behind T would draw no v2 item at all until it got there (belt_lines_draw.gd's floor reads this)
		tables_from_.store(T, std::memory_order_release);
		resync = true;
		st_resync_++;
	} else {
		bool all_dirty = false;
		if (resync_touched_) {
			all_dirty = !E.marks_since(mark_seq_, s_dirty_);
		}
		bool marked_held = false; // (an event at the tables' tick itself, with no rewind: apply_now after a capture)
		if (resync_touched_ && !all_dirty && s_dirty_.size() == E.lines.size()) {
			for (int64_t m : s_dirty_) {
				marked_held = marked_held || m <= cap_old;
			}
		}
		if ((E.stats.rewound_ticks != seen_rewound_ || marked_held) && resync_touched_ && !all_dirty && T >= cap_old &&
				T - cap_old <= held && s_dirty_.size() == E.lines.size()) {
			st_rewinds_ += E.stats.rewound_ticks != seen_rewound_ ? 1 : 0;
			// Lines an event changed at or before the tables' tick, and every line joined to them (a hand-over, the
			// room at a line's end): the replay can differ only there. From the lowest such tick - 1.
			s_relay_.assign(E.lines.size(), 0);
			std::vector<int32_t> stack;
			int64_t low = INT64_MAX;
			for (size_t li = 0; li < E.lines.size(); ++li) {
				if (s_dirty_[li] <= cap_old && !s_relay_[li]) {
					s_relay_[li] = 1;
					stack.push_back(int32_t(li));
				}
			}
			int64_t n_relay = 0;
			while (!stack.empty()) {
				const int32_t li = stack.back();
				stack.pop_back();
				n_relay++;
				low = std::min(low, s_dirty_[size_t(li)]);
				const Line &L = E.lines[size_t(li)];
				auto visit = [&](int32_t o) {
					if (o >= 0 && size_t(o) < s_relay_.size() && !s_relay_[size_t(o)]) {
						s_relay_[size_t(o)] = 1;
						stack.push_back(o);
					}
				};
				visit(L.next_line);
				for (int32_t f : L.feeders) {
					visit(f);
				}
				for (int32_t o : L.jlinks) {
					visit(o); // (M2) lines joined through a splitter side or a side-load
				}
			}
			// Cross-line relabels already applied after the estimated resync tick couple clean and dirty lines across swaps.
			if (relabel_resync_ && n_relay > 0 && !rl_done_.empty()) {
				bool relabel_more = true;
				while (relabel_more) {
					relabel_more = false;
					int64_t r_est = std::min<int64_t>(cap_old, low == INT64_MAX ? cap_old : low - 1);
					if (T - r_est > held) {
						r_est = T - held;
					}
					if (r_est > T) {
						r_est = T;
					}
					for (const auto &kv : rl_done_) {
						if (kv.first <= r_est) {
							continue;
						}
						for (const DoneRelabel &dr : kv.second) {
							const int32_t la = dr.la >= 0 ? dr.la : rec_line_locked(dr.a);
							const int32_t lb = dr.lb >= 0 ? dr.lb : rec_line_locked(dr.b);
							if (la < 0 || lb < 0 || size_t(la) >= s_relay_.size() || size_t(lb) >= s_relay_.size()) {
								continue;
							}
							const bool ma = s_relay_[size_t(la)] != 0;
							const bool mb = s_relay_[size_t(lb)] != 0;
							if (ma != mb) {
								const int32_t add = ma ? lb : la;
								s_relay_[size_t(add)] = 1;
								stack.push_back(add);
								relabel_more = true;
							}
						}
					}
					while (!stack.empty()) {
						const int32_t li = stack.back();
						stack.pop_back();
						n_relay++;
						low = std::min(low, s_dirty_[size_t(li)]);
						const Line &L = E.lines[size_t(li)];
						auto visit2 = [&](int32_t o) {
							if (o >= 0 && size_t(o) < s_relay_.size() && !s_relay_[size_t(o)]) {
								s_relay_[size_t(o)] = 1;
								stack.push_back(o);
							}
						};
						visit2(L.next_line);
						for (int32_t f : L.feeders) {
							visit2(f);
						}
						for (int32_t o : L.jlinks) {
							visit2(o);
						}
					}
				}
			}
			if (n_relay == 0) {
				st_resync_none_++; // (the replay changed nothing the tables hold: a plain capture)
			} else {
				R = std::min<int64_t>(cap_old, low == INT64_MAX ? cap_old : low - 1);
				if (T - R > held) {
					st_lost_++;
					R = T - held; // (>= the tables' tick - held: every clean line's ticks after it are still in the ring)
				}
				if (R > T) {
					R = T;
				}
				partial = true;
				resync = true;
				st_resync_from_ = R;
				st_resync_part_++;
				st_resync_lines_ += n_relay;
				truncate_lines(R, s_relay_);
			}
		} else if (E.stats.rewound_ticks != seen_rewound_) {
			st_rewinds_++;
			if (yield_resync_ && E.stats.rewind_low != INT64_MAX) {
				// (--belt-v2-yield-resync) from the lowest tick a rewind reached: what is right in the tables before it
				// stays (the sum of the update's rewinds went back far past it, often the whole window)
				R = std::min<int64_t>(R, E.stats.rewind_low);
			} else {
				R = std::min<int64_t>(R, cap_old - (E.stats.rewound_ticks - seen_rewound_));
			}
			resync = true;
			st_resync_from_ = R;
		}
		if (!partial) {
			if (T - R > held) {
				st_lost_++;
				R = T - held;
				resync = true;
			}
			if (R > T) {
				R = T;
			}
			if (resync) {
				truncate_after(R);
			}
		}
	}
	cap_resync_.store(resync);
	// (--belt-v2-yield-resync) a waiting frame let in here: the tables complete for every tick it draws (a plain capture
	// adds only ticks after cap_tick_; a resync's truncation and re-lay start at R, past the drawn clock + YIELD_AHEAD)
	auto yield_here = [&](bool in_resync) {
		if (!lk || !yield_resync_ || rebuilt || !frame_wants_.load()) {
			return;
		}
		const int64_t f0 = frame_t0_.load();
		if (in_resync && (f0 > INT64_MAX - YIELD_AHEAD || R < f0 + YIELD_AHEAD)) {
			return; // (no frame drawn yet, or the resync reaches back to what it draws)
		}
		mid_capture_ = true;
		st_yields_++;
		st_yields_resync_ += in_resync ? 1 : 0;
		lk->unlock();
		while (frame_wants_.load()) {
			std::this_thread::yield();
		}
		lk->lock();
		mid_capture_ = false;
	};
	seen_ticks_ = E.stats.ticks;
	seen_rewound_ = E.stats.rewound_ticks;
	const_cast<Engine &>(E).stats.rewind_low = INT64_MAX; // (taken: the engine is idle while it is captured)
	seen_lines_ = E.lines.size();
	const bool patched = !rebuilt && E.stats.patches != seen_patches_; // (v2-build-flicker)
	seen_patches_ = E.stats.patches;

	// Backward sweep T .. R+1: each changed line's state at the end of each tick, from the ring.
	using Cur = SweepCur;
	if (sweep_cur_.size() < E.lines.size()) {
		sweep_cur_.resize(E.lines.size());
	}
	if (++sweep_cur_stamp_ == 0) {
		for (SweepCur &c : sweep_cur_) {
			c.stamp = 0;
		}
		sweep_cur_stamp_ = 1;
	}
	const uint32_t cstamp = sweep_cur_stamp_;
	std::vector<SweepCur> &cur = sweep_cur_;
	auto cur_of = [&](int32_t li) -> Cur & {
		Cur &c = cur[li];
		if (c.stamp != cstamp) {
			const Line &L = E.lines[li];
			c.stamp = cstamp;
			c.blocks.assign(L.blocks.begin(), L.blocks.end());
			c.head = L.head;
			c.size = int32_t(L.items.size());
			c.src = L.items.data();
			c.src_n = int32_t(L.items.size());
		}
		return c;
	};
	const int64_t n_ticks = T - R;
	std::vector<std::vector<Snap>> &per = sweep_per_;
	if (per.size() < size_t(std::max<int64_t>(n_ticks, 0))) {
		per.resize(size_t(n_ticks));
	}
	for (int64_t q = 0; q < n_ticks; ++q) {
		per[size_t(q)].clear();
	}
	sweep_pool_.clear();
	std::vector<uint8_t> &iflags = sweep_iflags_;
	iflags.assign(E.lines.size(), 0);
	std::vector<int32_t> &pre_size = sweep_pre_size_;
	pre_size.assign(E.lines.size(), INT32_MAX);
	for (int64_t u = T; u > R; --u) {
		const Engine::TickUndo *U = E.undo_at(u);
		if (!U) {
			break; // (cannot happen: R >= T - held)
		}
		if (((T - u) & 7) == 7) {
			yield_here(resync); // (the sweep reads only the engine)
		}
		std::vector<Snap> &out = per[size_t(u - R - 1)];
		// (each line's item-list writes this tick, looked up once: 1 laid again, 2 an old inner gap rewritten)
		++sweep_stamp_;
		if (sweep_seen_.size() != E.lines.size()) {
			sweep_seen_.assign(E.lines.size(), 0);
		}
		// (--belt-v2-sweep=first) a line saved twice in one tick (an event applied at the tick it had been stepped) is
		// put back by the engine from its first save, the state before the tick: the later one is a mid-tick state
		if (sweep_first_) {
			for (auto it = U->saves.rbegin(); it != U->saves.rend(); ++it) {
				pre_size[it->line] = it->size;
			}
		} else {
			for (const Engine::LineSave &s : U->saves) {
				pre_size[s.line] = s.size;
			}
		}
		for (const Engine::ItemsSave &is : U->isaves) {
			if (is.gap_idx < 0) {
				iflags[is.line] |= 1;
			} else if (is.gap_idx < pre_size[is.line]) {
				iflags[is.line] |= 2;
			}
		}
		out.reserve(U->saves.size());
		for (const Engine::LineSave &s : U->saves) {
			if (sweep_first_) {
				if (sweep_seen_[size_t(s.line)] == sweep_stamp_) {
					st_sweep_dup_++;
					continue; // (its first save is the state before the tick: already taken)
				}
				sweep_seen_[size_t(s.line)] = sweep_stamp_;
			}
			Cur &c = cur_of(s.line);
			if (partial && u <= cap_old && !s_relay_[size_t(s.line)]) {
				// (a line the replay left as the tables hold it: only its state before this tick is needed)
				c.blocks.assign(U->bpool.begin() + s.b_off, U->bpool.begin() + s.b_off + s.b_len);
				c.head = s.head;
				c.size = s.size;
				continue;
			}
			Snap sn;
			sn.li = s.line;
			sn.b_off = uint32_t(sweep_pool_.size());
			sn.blocks.n = c.blocks.size();
			sweep_pool_.insert(sweep_pool_.end(), c.blocks.begin(), c.blocks.end());
			sn.head = c.head;
			sn.size = c.size;
			sn.src = c.src;
			sn.src_n = c.src_n;
			sn.rebuilt = (iflags[s.line] & 1) != 0;
			sn.gap_old = (iflags[s.line] & 2) != 0;
			out.push_back(std::move(sn));
			c.blocks.assign(U->bpool.begin() + s.b_off, U->bpool.begin() + s.b_off + s.b_len);
			c.head = s.head;
			c.size = s.size;
		}
		for (const Engine::ItemsSave &is : U->isaves) {
			iflags[is.line] = 0;
		}
		for (auto it = U->isaves.rbegin(); it != U->isaves.rend(); ++it) {
			if (it->gap_idx >= 0) {
				continue;
			}
			Cur &c = cur_of(it->line);
			c.src = U->ipool.data() + it->i_off;
			c.src_n = it->i_len;
		}
	}
	for (int64_t q = 0; q < n_ticks; ++q) {
		for (Snap &sn : per[size_t(q)]) {
			sn.blocks.p = sweep_pool_.data() + sn.b_off; // (the pool no longer grows)
		}
	}
	// (M2 D2) relabels the engine made on ticks the tables already hold (the wire relabels on a read's tick, rewound to it):
	// the records swap ids now, before anything at or after R is laid, so the items keep their records
	for (int64_t u = T - int64_t(E.held()) + 1; u <= R && cap_old != INT64_MIN; ++u) {
		apply_relabels(u);
	}
	if (resync) {
		// Every line again at R (the items keep their records where nothing changed).
		if (mirrors_.size() != E.lines.size()) {
			mirrors_.resize(E.lines.size()); // (a patch added lines: the others' mirrors stay)
		}
		auto relaid = [&](int32_t line) {
			return !partial || (line >= 0 && size_t(line) < s_relay_.size() && s_relay_[size_t(line)] != 0);
		};
		uint32_t rstamp = 0;
		if (resync_prune_) {
			rstamp = ++resync_stamp_;
			if (rstamp == 0) {
				for (ItemRec &rc : recs_) {
					rc.resync_seen = 0;
				}
				rstamp = ++resync_stamp_;
			}
		}
		resync_cur_stamp_ = rstamp;
		bool all_relaid_ok = true;
		for (size_t li = 0; li < E.lines.size(); ++li) {
			if (!relaid(int32_t(li))) {
				continue;
			}
			Cur &c = cur_of(int32_t(li));
			if (!slow_path(int32_t(li), R, c.head, c.size, false)) {
				all_relaid_ok = false;
			}
			if ((li & 31) == 31) {
				yield_here(true);
			}
		}
		resync_cur_stamp_ = 0;
		if (partial) {
			tmp_blk_work_.clear();
			for (size_t li = 0; li < E.lines.size() && li < line_blks_.size(); ++li) {
				if (relaid(int32_t(li))) {
					const auto &vec = line_blks_[li];
					tmp_blk_work_.insert(tmp_blk_work_.end(), vec.begin(), vec.end());
				}
			}
			for (int32_t bi : tmp_blk_work_) {
				DBlock &b = blocks_[size_t(bi)];
				if (b.live && b.dead < 0 && b.seen != R) {
					b.dead = R;
					b.moving = false;
					b.mod_seq = next_mod_seq_++;
					bump_line_gen(b.line);
					if (gpu_legacy_on()) {
						mark_gpu_blk_dirty(bi);
					}
				}
			}
			tmp_rec_work_.clear();
			for (size_t li = 0; li < E.lines.size() && li < line_recs_.size(); ++li) {
				if (relaid(int32_t(li))) {
					const auto &vec = line_recs_[li];
					tmp_rec_work_.insert(tmp_rec_work_.end(), vec.begin(), vec.end());
				}
			}
			for (int32_t ri : tmp_rec_work_) {
				ItemRec &rc = recs_[size_t(ri)];
				if (!rc.live || rc.hist.empty()) {
					continue;
				}
				const Entry &e = rc.hist.back();
				if (e.blk >= 0 && relaid(blocks_[e.blk].line)) {
					const bool dead_blk = !blocks_[e.blk].live || blocks_[e.blk].dead >= 0;
					const bool zombie = rstamp != 0 && all_relaid_ok && rc.resync_seen != rstamp;
					if (dead_blk || zombie) {
						if (!dead_blk && zombie) {
							st_resync_zombies_++;
						}
						add_entry(rc, R, -1, 0, rc.kind, rc.stack);
					}
				}
			}
		} else {
			for (size_t bi = 0; bi < blocks_.size(); ++bi) {
				DBlock &b = blocks_[bi];
				if (b.live && b.dead < 0 && b.seen != R && relaid(b.line)) {
					b.dead = R;
					b.moving = false;
					b.mod_seq = next_mod_seq_++;
					bump_line_gen(b.line);
					if (gpu_legacy_on()) {
						mark_gpu_blk_dirty(int32_t(bi));
					}
				}
			}
			// Records left on blocks no line kept are items gone by R.
			// (--belt-v2-resync-prune) Also prune zombie records on surviving DBlocks that were not seen on any relaid line at R.
			for (ItemRec &rc : recs_) {
				if (!rc.live || rc.hist.empty()) {
					continue;
				}
				const Entry &e = rc.hist.back();
				if (e.blk >= 0 && relaid(blocks_[e.blk].line)) {
					const bool dead_blk = !blocks_[e.blk].live || blocks_[e.blk].dead >= 0;
					const bool zombie = rstamp != 0 && all_relaid_ok && rc.resync_seen != rstamp;
					if (dead_blk || zombie) {
						if (!dead_blk && zombie) {
							st_resync_zombies_++;
						}
						add_entry(rc, R, -1, 0, rc.kind, rc.stack);
					}
				}
			}
		}
		end_tick(R);
	}
	const int64_t t_sweep = now_us();
	st_sweep_us_ += t_sweep - t_start;
	bool kept_back = !partial;
	for (int64_t u = R + 1; u <= T; ++u) {
		if (!kept_back && u > cap_old) {
			// (partial resync) past the tables' old tick every line is captured: the clean lines' moving blocks again
			for (int32_t d : s_kept_moving_) {
				if (blocks_[size_t(d)].live && blocks_[size_t(d)].moving) {
					moving_.push_back(d);
				}
			}
			kept_back = true;
		}
		// (M2 D2) the engine's relabels of tick u: the records swap ids first, so the tick's items find theirs
		apply_relabels(u);
		for (const Snap &S : per[size_t(u - R - 1)]) {
			const int64_t tq = now_us();
			if (!cheap_path(S, u)) {
				const int64_t ts = now_us();
				st_quickfail_us_ += ts - tq;
				slow_path(S.li, u, S.head, S.size, true);
				st_slow_us_ += now_us() - ts;
			} else {
				st_quick_us_ += now_us() - tq;
			}
		}
		const int64_t te = now_us();
		end_tick(u);
		st_end_us_ += now_us() - te;
		if (resync && u < T) {
			yield_here(true);
		} else if (lk && !resync && u < T && u >= frame_t0_.load() + YIELD_AHEAD && frame_wants_.load()) {
			// (--belt-v2-capture-yield) a frame is waiting: the tables are complete to u, past what it draws; let it in
			mid_capture_ = true;
			st_yields_++;
			lk->unlock();
			while (frame_wants_.load()) {
				std::this_thread::yield();
			}
			lk->lock();
			mid_capture_ = false;
		}
	}
	if (!kept_back) {
		for (int32_t d : s_kept_moving_) {
			if (blocks_[size_t(d)].live && blocks_[size_t(d)].moving) {
				moving_.push_back(d);
			}
		}
	}
	s_kept_moving_.clear();
	if (!rl_done_.empty()) {
		for (auto it = rl_done_.begin(); it != rl_done_.end();) {
			it = it->first <= T - int64_t(E.held()) - 1 ? rl_done_.erase(it) : std::next(it);
		}
	}
	mark_seq_ = E.mark_seq();
	if (patched) {
		topo_gen_++;
		// (v2-build-flicker) the records before the re-lay moved onto the lines the patch made
		if (patch_rehome_ && resync && (!partial || rehome_partial_)) {
			rehome_after_patch(R);
		} else if (patch_rehome_) {
			st_rehome_skip_++;
		}
	}
	if (rebuilt || patched || !lay_ok_) {
		save_layout();
	}
	const int64_t cap_cur = cap_tick_.load(std::memory_order_acquire);
	st_ticks_ += std::max<int64_t>(T - (cap_cur == INT64_MIN ? T : cap_cur), 0);
	if (snap_on()) {
		const int64_t t0 = frame_t0_.load(std::memory_order_acquire);
		if (t0 < INT64_MAX && t0 > INT64_MIN + 4 && t0 != snap_pruned_t0_) {
			snap_prune_locked(t0);
		}
		// Publish snapshot BEFORE storing cap_tick_ (release) so captured_tick() acquire guarantees snap >= T.
		publish_snap_locked(T);
	}
	cap_tick_.store(T, std::memory_order_release);
	st_capture_us_ += now_us() - t_start;
	cap_resync_.store(false);
	return int(n_ticks);
}

// (v2-build-flicker) Every line's pieces (keys, offsets, lengths) as the engine has them now: the layout the drawing's
// records were laid on, for rehome_after_patch() after the next patch.
void BeltLinesDrawNative::save_layout() {
	const Engine &E = *eng_;
	lay_.resize(E.lines.size());
	lay_speed_.resize(E.lines.size());
	for (size_t li = 0; li < E.lines.size(); ++li) {
		const Line &L = E.lines[li];
		std::vector<LayP> &v = lay_[li];
		v.resize(L.pieces.size());
		lay_speed_[li] = L.speed;
		for (size_t k = 0; k < L.pieces.size(); ++k) {
			const Piece &P = E.pieces[size_t(L.pieces[k])];
			v[k].key = P.key;
			v[k].off = P.off;
			v[k].len = P.length;
			v[k].pi = L.pieces[k];
		}
	}
	lay_ok_ = true;
	// (--belt-v2-gone-ghost) its geometry: the GeoSnap published for this piece table (the capture's publish, next)
	lay_geo_.reset();
	lay_seq_ = geo_seq_;
	lay_epoch_ = geo_epoch_seen_;
}

// (--belt-v2-gone-ghost) The published geometry is the saved layout's (same piece table): kept for the next patch's ghosts.
void BeltLinesDrawNative::lay_geo_check_locked() {
	if (lay_ok_ && lay_seq_ == geo_seq_ && lay_epoch_ == geo_epoch_seen_) {
		std::lock_guard<std::mutex> sl(snap_mx_);
		lay_geo_ = published_geo_;
	}
}

// (--belt-v2-gone-ghost) Ghost lines whose blocks are all past the drawn clock (as snap_prune_locked frees dead blocks)
void BeltLinesDrawNative::ghosts_prune_locked(int64_t t0) {
	bool any = false;
	for (GhostLine &g : ghosts_) {
		if (g.live && g.dead < t0 - 2) {
			g.live = false;
			g.pieces.clear();
			g.geos.clear();
			any = true;
		}
	}
	if (any) {
		geo_gen_++;
		topo_gen_++;
		drawn_key_ok_ = false;
	}
}

// (v2-build-flicker, --belt-v2-patch-rehome) After Engine::patch(): the lines whose layout changed (made again with an id
// reused, shrunk, joined, or left empty) hold new pieces at new offsets, but the records before `c` (the tick every line
// was laid again at) are places on the old lines. Each such entry within REHOME_BACK ticks of c is re-written tick by
// tick: the old place's piece (by key, from lay_) is found in the new table, and the entry goes onto a copy of its block
// on that piece's new line shifted by the offset's change (one copy per block, line and shift; dead at c), or onto no
// block (not drawn) where the piece is gone. An entry still running at c on its old block keeps it from c on.
// (--belt-v2-turn-ghost) The piece's geometry in the saved layout's GeoSnap is not its geometry now (turned, moved).
bool BeltLinesDrawNative::geo_moved(int32_t old_pi, int32_t new_pi) const {
	if (!lay_geo_ || old_pi < 0 || size_t(old_pi) >= lay_geo_->geo.size() || new_pi < 0 || size_t(new_pi) >= geo_.size()) {
		return false;
	}
	const Geo &a = lay_geo_->geo[size_t(old_pi)];
	const Geo &b = geo_[size_t(new_pi)];
	if (!a.has || !b.has) {
		return false; // (no geometry either side: nothing drawn differently)
	}
	if (a.hidden != b.hidden || a.n != b.n) {
		return true;
	}
	for (int k = 0; k < a.n; ++k) {
		if (std::fabs(a.x[k] - b.x[k]) > 0.02f || std::fabs(a.z[k] - b.z[k]) > 0.02f) {
			return true;
		}
	}
	return false;
}

void BeltLinesDrawNative::rehome_after_patch(int64_t c) {
	if (!lay_ok_ || !eng_) {
		st_rehome_skip_++;
		return;
	}
	const Engine &E = *eng_;
	const bool turns = turn_ghost_ && gone_ghost_ && snap_on() && lay_geo_ != nullptr;
	std::vector<uint8_t> chg(lay_.size(), 0);
	bool any = false;
	for (size_t li = 0; li < lay_.size(); ++li) {
		const std::vector<LayP> &v = lay_[li];
		if (v.empty()) {
			continue;
		}
		bool same = li < E.lines.size() && E.lines[li].pieces.size() == v.size();
		for (size_t k = 0; same && k < v.size(); ++k) {
			const Piece &P = E.pieces[size_t(E.lines[li].pieces[k])];
			same = P.key == v[k].key && P.off == v[k].off && P.length == v[k].len;
			if (same && turns && geo_moved(v[k].pi, E.lines[li].pieces[k])) {
				same = false;
				st_turn_pieces_++;
			}
		}
		if (!same) {
			chg[li] = 1;
			any = true;
		}
	}
	if (!any) {
		return;
	}
	st_rehome_++;
	drawn_key_ok_ = false;
	auto old_block = [&](int32_t blk) {
		if (blk < 0 || size_t(blk) >= blocks_.size()) {
			return false;
		}
		const DBlock &b = blocks_[size_t(blk)];
		return b.live && b.born < c && b.line >= 0 && size_t(b.line) < chg.size() && chg[size_t(b.line)] != 0;
	};
	// an old line's place -> the new line and the shift of its piece's offset; false: the piece is gone
	auto map_place = [&](int32_t li, int32_t q, int32_t &nl, int32_t &delta) {
		const std::vector<LayP> &v = lay_[size_t(li)];
		size_t lo = 0, hi = v.size();
		while (hi - lo > 1) {
			const size_t mid = (lo + hi) / 2;
			if (v[mid].off <= q) {
				lo = mid;
			} else {
				hi = mid;
			}
		}
		const int32_t pi = E.piece_index(v[lo].key);
		if (pi < 0) {
			return false;
		}
		const Piece &P = E.pieces[size_t(pi)];
		if (P.line < 0 || size_t(P.line) >= E.lines.size()) {
			return false;
		}
		if (turns && geo_moved(v[lo].pi, pi)) {
			return false; // (turned: drawn on its old geometry, the ghost line, until the re-lay)
		}
		nl = P.line;
		delta = P.off - v[lo].off;
		return true;
	};
	// (--belt-v2-gone-ghost) an old line with a piece gone: a ghost line, its copy with the old geometry
	std::map<int32_t, int32_t> glines;
	auto ghost_line_of = [&](int32_t oline) {
		auto it = glines.find(oline);
		if (it != glines.end()) {
			return it->second;
		}
		int32_t g = -1;
		if (gone_ghost_ && snap_on() && lay_geo_ && oline >= 0 && size_t(oline) < lay_.size()) {
			GhostLine GL;
			GL.live = true;
			GL.dead = c;
			GL.speed = size_t(oline) < lay_speed_.size() ? lay_speed_[size_t(oline)] : 0;
			for (const LayP &p : lay_[size_t(oline)]) {
				Geo geo;
				if (p.pi >= 0 && size_t(p.pi) < lay_geo_->geo.size()) {
					geo = lay_geo_->geo[size_t(p.pi)];
				}
				GL.pieces.push_back({ int32_t(GL.geos.size()), p.off, p.len });
				GL.geos.push_back(geo);
				GL.length = std::max(GL.length, p.off + p.len);
			}
			for (size_t q = 0; q < ghosts_.size() && g < 0; ++q) {
				g = ghosts_[q].live ? -1 : int32_t(q);
			}
			if (g < 0) {
				g = int32_t(ghosts_.size());
				ghosts_.emplace_back();
			}
			ghosts_[size_t(g)] = std::move(GL);
			geo_gen_++;
			topo_gen_++;
			st_ghost_lines_++;
		}
		glines[oline] = g;
		return g;
	};
	std::map<std::tuple<int32_t, int32_t, int32_t>, int32_t> ghosts;
	auto ghost_of = [&](int32_t ob, int32_t nl, int32_t delta) {
		const auto key = std::make_tuple(ob, nl, delta);
		auto it = ghosts.find(key);
		if (it != ghosts.end()) {
			return it->second;
		}
		const int64_t born = blocks_[size_t(ob)].born;
		const int32_t gb = new_block(nl, born, 0); // (blocks_ may grow: no reference held across it)
		DBlock &g = blocks_[size_t(gb)];
		g.kf = blocks_[size_t(ob)].kf;
		for (KF &f : g.kf) {
			f.p += delta;
		}
		g.seen = blocks_[size_t(ob)].seen;
		retire(gb, c);
		ghosts[key] = gb;
		st_rehome_ghosts_++;
		st_ghost_blocks_ += nl >= GHOST_LINE ? 1 : 0;
		return gb;
	};
	std::vector<Entry> out;
	for (size_t i = 0; i < recs_.size(); ++i) {
		ItemRec &r = recs_[i];
		if (!r.live || r.hist.empty()) {
			continue;
		}
		bool touch = false;
		for (size_t q = 0; q < r.hist.size() && !touch; ++q) {
			touch = r.hist[q].from < c && old_block(r.hist[q].blk);
		}
		if (!touch) {
			continue;
		}
		out.clear();
		size_t first_after = r.hist.size();
		for (size_t q = 0; q < r.hist.size(); ++q) {
			if (r.hist[q].from >= c) {
				first_after = q;
				break;
			}
		}
		bool gone = false;
		for (size_t q = 0; q < first_after; ++q) {
			const Entry e = r.hist[q];
			const int64_t end = q + 1 < r.hist.size() ? std::min<int64_t>(r.hist[q + 1].from, c) : c;
			const int64_t a = std::max<int64_t>(e.from, c - REHOME_BACK);
			if (!old_block(e.blk) || a >= end) {
				out.push_back(e);
				continue;
			}
			if (e.from < a) {
				out.push_back(e); // (before the window: never drawn again)
			}
			const int32_t ob = e.blk;
			const int32_t oline = blocks_[size_t(ob)].line;
			int32_t cur = INT32_MIN;
			for (int64_t t = a; t < end; ++t) {
				int32_t nl = -1, delta = 0;
				const int32_t qp = place_at(blocks_[size_t(ob)], t) + e.off;
				int32_t tgt = -1;
				if (map_place(oline, qp, nl, delta)) {
					tgt = ghost_of(ob, nl, delta);
				} else {
					const int32_t g = ghost_line_of(oline);
					if (g >= 0) {
						tgt = ghost_of(ob, GHOST_LINE + g, 0);
					}
				}
				gone = gone || tgt < 0;
				if (tgt != cur) {
					if (!out.empty() && out.back().from == t) {
						out.back().blk = tgt;
						out.back().off = tgt < 0 ? 0 : e.off;
						out.back().kind = e.kind;
						out.back().stack = e.stack;
					} else {
						out.push_back({ t, tgt, tgt < 0 ? 0 : e.off, e.kind, e.stack });
					}
					cur = tgt;
				}
			}
			// (still on its old block at c: it keeps it from c on, laid on the new line there)
			if (q + 1 == first_after && first_after == r.hist.size()) {
				const DBlock &b = blocks_[size_t(ob)];
				if (b.dead < 0 || b.dead > c) {
					out.push_back({ c, ob, e.off, e.kind, e.stack });
				}
			}
		}
		for (size_t q = first_after; q < r.hist.size(); ++q) {
			out.push_back(r.hist[q]);
		}
		// two alike in a row: the later one goes
		size_t w = 0;
		for (size_t q = 0; q < out.size(); ++q) {
			if (w > 0 && out[w - 1].blk == out[q].blk && out[w - 1].off == out[q].off &&
					(out[q].blk < 0 || (out[w - 1].kind == out[q].kind && out[w - 1].stack == out[q].stack))) {
				continue;
			}
			out[w++] = out[q];
		}
		out.resize(w);
		const size_t skip = out.size() > size_t(HISTORY_CAP) ? out.size() - size_t(HISTORY_CAP) : 0;
		r.hist.clear();
		for (size_t q = skip; q < out.size(); ++q) {
			r.hist.push_back(out[q]);
		}
		hist_writes_++;
		r.mod_seq = next_mod_seq_++;
		const int32_t old_il = r.idx_line;
		rec_update_line_index(int32_t(i));
		bump_line_gen(old_il);
		bump_line_gen(r.idx_line);
		if (gpu_legacy_on()) {
			mark_gpu_rec_dirty(int32_t(i));
		}
		st_rehome_items_++;
		st_rehome_gone_ += gone ? 1 : 0;
	}
}

uint64_t BeltLinesDrawNative::tables_hash() const {
	uint64_t h = 1469598103934665603ULL;
	auto mix = [&h](uint64_t v) {
		h ^= v;
		h *= 1099511628211ULL;
		h ^= h >> 29;
	};
	mix(uint64_t(cap_tick_.load(std::memory_order_acquire)));
	mix(uint64_t(recs_.size()));
	for (const ItemRec &r : recs_) {
		if (!r.live) {
			mix(0);
			continue;
		}
		mix(r.uid);
		mix(uint64_t(uint32_t(r.kind)) | (uint64_t(uint32_t(r.stack)) << 32));
		mix(uint64_t(r.hist.size()));
		for (size_t k = 0; k < r.hist.size(); ++k) {
			mix(uint64_t(r.hist[k].from));
			mix(uint64_t(uint32_t(r.hist[k].blk)) | (uint64_t(uint32_t(r.hist[k].off)) << 32));
			mix(uint64_t(uint32_t(r.hist[k].kind)) | (uint64_t(uint32_t(r.hist[k].stack)) << 32));
		}
	}
	mix(uint64_t(blocks_.size()));
	for (const DBlock &b : blocks_) {
		if (!b.live) {
			mix(1);
			continue;
		}
		mix(uint64_t(uint32_t(b.line)) | (uint64_t(b.moving ? 1 : 0) << 32));
		mix(uint64_t(b.born));
		mix(uint64_t(b.dead));
		mix(uint64_t(b.seen));
		mix(uint64_t(b.kf.size()));
		for (const KF &k : b.kf) {
			mix(uint64_t(k.t));
			mix(uint64_t(uint32_t(k.p)) | (uint64_t(uint32_t(k.v)) << 32));
		}
	}
	return h;
}

// ------------------------------------------------------------------ evaluation

const BeltLinesDrawNative::Entry *BeltLinesDrawNative::entry_at(const ItemRec &r, int64_t t) {
	for (size_t i = r.hist.size(); i-- > 0;) {
		if (r.hist[i].from <= t) {
			return &r.hist[i];
		}
	}
	return nullptr;
}

void BeltLinesDrawNative::point(int32_t line, double place, float &x, float &z, bool &hidden) const {
	hidden = false;
	const Line &L = eng_->lines[line];
	int32_t pi = eng_->piece_at(L, int32_t(std::floor(place)));
	if (pi < 0) {
		pi = L.pieces.empty() ? -1 : L.pieces.front();
	}
	if (pi < 0 || size_t(pi) >= geo_.size() || !geo_[pi].has) {
		// no geometry given: along x by line place, a row a line (tests)
		x = float(-place / 256.0);
		z = float(line);
		return;
	}
	const Piece &P = eng_->pieces[pi];
	const Geo &g = geo_[pi];
	hidden = g.hidden;
	double f = (place - P.off) / double(std::max(P.length, 1));
	f = std::min(std::max(f, 0.0), 1.0);
	const double s = f * double(g.n - 1);
	int i = std::min(int(s), g.n - 2);
	const float w = float(s - i);
	x = g.x[i] + (g.x[i + 1] - g.x[i]) * w;
	z = g.z[i] + (g.z[i + 1] - g.z[i]) * w;
}

// (--belt-v2-dead-line=hold) A history entry whose line the engine no longer has (a restitch took it while the drawn clock
// still reads before it) has no geometry: the item was drawn at x = -place/256, z = line, nowhere near the belt, for
// as long as the drawn clock lags the restitch. The next entry (laid at the restitch) stands in: the item waits at
// that entry's first place (place_at clamps before a block's first keyframe) until the clock reaches it.
const BeltLinesDrawNative::Entry *BeltLinesDrawNative::skip_dead_snap(const Hist &h, const Entry *e, const EvalSnap &snap) {
	if (!dead_hold_s_ || !e) {
		return e;
	}
	const size_t n_topo_lines = snap.topo ? snap.topo->lines.size() : 0;
	for (;;) {
		if (e->blk < 0 || size_t(e->blk) >= snap.blocks.size()) {
			return e;
		}
		const int32_t ln = snap.blocks[size_t(e->blk)].line;
		if (ln >= 0 && size_t(ln) < n_topo_lines && snap.topo->lines[size_t(ln)].p_n > 0) {
			return e;
		}
		if (ln < 0) {
			return e;
		}
		const size_t i = size_t(e - &h[0]);
		if (i + 1 >= h.size()) {
			return e;
		}
		e = &h[i + 1];
	}
}

const BeltLinesDrawNative::Entry *BeltLinesDrawNative::entry_at_snap_item(const EvalSnap &snap, const SnapItem &it, int64_t t) {
	if (it.hist_n == 0) {
		return nullptr;
	}
	const Entry *base = snap.entries.data() + it.hist_off;
	for (size_t i = size_t(it.hist_n); i-- > 0;) {
		if (base[i].from <= t) {
			return &base[i];
		}
	}
	return nullptr;
}

const BeltLinesDrawNative::Entry *BeltLinesDrawNative::skip_dead_snap_item(const EvalSnap &snap, const SnapItem &it, const Entry *e) {
	if (!dead_hold_s_ || !e || it.hist_n == 0) {
		return e;
	}
	const Entry *base = snap.entries.data() + it.hist_off;
	const TopoSnap *topo = snap.topo.get();
	const size_t n_topo_lines = topo ? topo->lines.size() : 0;
	for (;;) {
		if (e->blk < 0 || size_t(e->blk) >= snap.blocks.size()) {
			return e;
		}
		const int32_t ln = snap.blocks[size_t(e->blk)].line;
		if (ln >= 0 && size_t(ln) < n_topo_lines && topo->lines[size_t(ln)].p_n > 0) {
			return e;
		}
		if (ln < 0) {
			return e;
		}
		const size_t i = size_t(e - base);
		if (i + 1 >= size_t(it.hist_n)) {
			return e;
		}
		e = &base[i + 1];
	}
}

const BeltLinesDrawNative::Entry *BeltLinesDrawNative::skip_dead(const Hist &h, const Entry *e) const {
	if (!dead_hold_s_ || !e || !eng_) {
		return e;
	}
	for (;;) {
		if (e->blk < 0 || size_t(e->blk) >= blocks_.size()) {
			return e;
		}
		const int32_t ln = blocks_[size_t(e->blk)].line;
		if (ln < 0) {
			return e;
		}
		if (size_t(ln) < eng_->lines.size() && !eng_->lines[size_t(ln)].pieces.empty()) {
			return e;
		}
		const size_t i = size_t(e - &h[0]);
		if (i + 1 >= h.size()) {
			return e;
		}
		e = &h[i + 1];
	}
}

bool BeltLinesDrawNative::eval_item(const ItemRec &r, double drawn, Vector3 &pos, int32_t &line, double &place, bool &hidden) const {
	const int64_t t0 = int64_t(std::floor(drawn));
	const double f = drawn - double(t0);
	const Entry *e0 = skip_dead(r.hist, entry_at(r, t0));
	if (!e0 || e0->blk < 0) {
		return false;
	}
	const DBlock &b0 = blocks_[e0->blk];
	line = b0.line;
	if (line < 0 || size_t(line) >= eng_->lines.size()) {
		return false;
	}
	const int32_t p0 = place_at(b0, t0) + e0->off;
	const Entry *e1 = f > 0.0 ? skip_dead(r.hist, entry_at(r, t0 + 1)) : nullptr;
	float x, z;
	hidden = false;
	if (e1 && e1->blk >= 0) {
		const DBlock &b1 = blocks_[e1->blk];
		const int32_t p1 = place_at(b1, t0 + 1) + e1->off;
		// (the same line and at most a step or two apart: along it; a ring's front going on at its back, or another
		// line: a straight blend in the world, one tick long)
		const int32_t step = std::abs(p1 - p0);
		// (the analytic tables' easing is a block's own motion, up to twice the line's speed: the limit isn't theirs)
		const int32_t limit = gpu_legacy_on() ? BLEND_FAR : blend_limit_for(eng_->lines[size_t(line)].speed);
		if (b1.line == b0.line && step_blends(p0, p1, limit)) {
			place = double(p0) + double(p1 - p0) * f;
			point(line, place, x, z, hidden);
		} else if (b1.line == b0.line && step <= BLEND_FAR) {
			place = double(p0);
			point(line, place, x, z, hidden);
		} else {
			float x1, z1;
			bool h1;
			point(line, double(p0), x, z, hidden);
			point(b1.line, double(p1), x1, z1, h1);
			if (b1.line == b0.line ? same_line_jump_far(x, z, x1, z1, limit) : jump_far(x, z, x1, z1)) {
				if (!draw_jump_hold_.load(std::memory_order_relaxed) && draw_jump_.load(std::memory_order_relaxed) > 0.0f && f >= 0.5) { // (v2-rebuild-frame) far apart: hold t0 when jump_hold on, else nearer tick
					x = x1;
					z = z1;
					hidden = h1;
				}
			} else {
				x += (x1 - x) * float(f);
				z += (z1 - z) * float(f);
				hidden = hidden && h1;
			}
			place = -1.0;
		}
	} else {
		place = double(p0);
		point(line, place, x, z, hidden);
	}
	pos = Vector3(x, height_, z);
	return true;
}

void BeltLinesDrawNative::hold_back(ItemRec &r, double drawn, int32_t line, double &place, Vector3 &pos, bool &hidden) {
	if (place < 0.0 || smooth_mode_ == SMOOTH_OFF) {
		r.sh_line = place >= 0.0 ? line : -1;
		r.sh_place = place >= 0.0 ? place : -1.0;
		r.sh_drawn = place >= 0.0 ? drawn : -1.0e30;
		r.sh_hold = -1.0;
		r.sh_lag = -1.0;
		return;
	}
	const bool strict = (smooth_mode_ == SMOOTH_STRICT);
	const double eff_back_cap = strict ? std::min(back_cap_, 16.0) : back_cap_;
	const double eff_hold_ticks = strict ? std::min(back_hold_ticks_, 6.0) : back_hold_ticks_;
	const double eff_ease_snap = strict ? std::min(ease_snap_, 32.0) : ease_snap_;
	auto has_rec_neighbor_conflict = [&](double raw_place, double cand_place, bool is_hold) -> bool {
		if (!strict) {
			return false;
		}
		const int64_t t0 = int64_t(std::floor(drawn));
		const double frac = drawn - double(t0);
		const double step = (ease_on_ && eng_ && line >= 0 && size_t(line) < eng_->lines.size())
				? double(eng_->lines[size_t(line)].speed)
				: 0.0;
		for (const ItemRec &or_rec : recs_) {
			if (!or_rec.live || &or_rec == &r || or_rec.hist.empty()) {
				continue;
			}
			const Entry *oe0 = skip_dead(or_rec.hist, entry_at(or_rec, t0));
			if (!oe0 || oe0->blk < 0 || size_t(oe0->blk) >= blocks_.size()) {
				continue;
			}
			const DBlock &ob0 = blocks_[size_t(oe0->blk)];
			if (!ob0.live || ob0.line != line) {
				continue;
			}
			double op = double(place_at(ob0, t0)) + double(oe0->off);
			if (frac > 0.0) {
				const Entry *oe1 = skip_dead(or_rec.hist, entry_at(or_rec, t0 + 1));
				if (oe1 && oe1->blk >= 0 && size_t(oe1->blk) < blocks_.size()) {
					const DBlock &ob1 = blocks_[size_t(oe1->blk)];
					if (ob1.live && ob1.line == line) {
						const double op1 = double(place_at(ob1, t0 + 1)) + double(oe1->off);
						if (!blend_limit_.load(std::memory_order_relaxed) || step_blends(op, op1, blend_limit_for(eng_->lines[size_t(line)].speed))) {
							op = op + (op1 - op) * frac;
						}
					}
				}
			}
			if (std::abs(op - raw_place) <= 1e-3) {
				continue;
			}
			if (is_hold) {
				if ((op < raw_place && (raw_place - op) <= double(GAP + 2)) || std::abs(cand_place - op) < double(GAP) - 0.5) {
					return true;
				}
			} else {
				double op_eff = op;
				if (or_rec.sh_line == line && or_rec.sh_drawn == drawn) {
					op_eff = or_rec.sh_place;
				} else if (step > 0.0 && or_rec.sh_line == line && drawn > or_rec.sh_drawn && drawn - or_rec.sh_drawn < 30.0) {
					const double o_allow = 2.0 * step * (drawn - or_rec.sh_drawn);
					const double o_fwd = or_rec.sh_place - op;
					const double o_lag = (or_rec.sh_lag < 0.0) ? or_rec.sh_drawn : or_rec.sh_lag;
					if (o_fwd > o_allow && o_fwd <= eff_ease_snap && drawn - o_lag <= ease_ticks_) {
						op_eff = or_rec.sh_place - o_allow;
					}
				}
				if (op > raw_place) {
					if (cand_place > op_eff - (double(GAP) - 0.5)) {
						return true;
					}
				} else if (std::abs(cand_place - op_eff) < double(GAP) - 0.5) {
					return true;
				}
			}
		}
		return false;
	};
	bool moved = false;
	if (line == r.sh_line && drawn == r.sh_drawn) {
		moved = place != r.sh_place; // (the same clock drawn again: as drawn)
		place = r.sh_place;
	} else if (line == r.sh_line && drawn > r.sh_drawn && drawn - r.sh_drawn < 30.0) {
		const double raw_place = place;
		const double back = raw_place - r.sh_place; // (a larger place is further from the line's front: behind)
		if (back_hold_ && back > 0.0 && back <= eff_back_cap) {
			double np = r.sh_place;
			if (back_slack_ > 0.0 && raw_place - np > back_slack_) {
				np = std::min(raw_place - back_slack_, np + back_glide_ * (drawn - r.sh_drawn));
			}
			const double hold_since = (r.sh_hold < 0.0) ? r.sh_drawn : r.sh_hold;
			if (drawn - hold_since > eff_hold_ticks) {
				np = std::min(raw_place, np + back_glide_ * (drawn - r.sh_drawn));
			}
			if (!has_rec_neighbor_conflict(raw_place, np, true)) {
				r.sh_lag = -1.0;
				r.sh_hold = hold_since;
				place = np;
				moved = true;
				st_back_held_.fetch_add(1, std::memory_order_relaxed);
			} else {
				r.sh_hold = -1.0;
				r.sh_lag = -1.0;
			}
		} else {
			r.sh_hold = -1.0;
			// (--belt-v2-ease) ahead of where it was drawn by more than the line can carry it in the time since: catch
			// up at twice the line's step, never faster (a block's items share the shift: all eased alike)
			const double fwd = r.sh_place - raw_place;
			double step = 0.0;
			if (ease_on_ && eng_ && size_t(line) < eng_->lines.size()) {
				step = double(eng_->lines[size_t(line)].speed);
			}
			const double allow = 2.0 * step * (drawn - r.sh_drawn);
			if (ease_on_ && step > 0.0 && fwd > allow) {
				if (r.sh_lag < 0.0) {
					r.sh_lag = r.sh_drawn;
				}
				const double cand_np = r.sh_place - allow;
				const bool occupied = has_rec_neighbor_conflict(raw_place, cand_np, false);
				if (occupied || fwd > eff_ease_snap || drawn - r.sh_lag > ease_ticks_) {
					st_ease_snaps_.fetch_add(1, std::memory_order_relaxed);
					r.sh_lag = -1.0; // (snapped to the tables)
				} else {
					place = cand_np;
					moved = true;
					st_eased_.fetch_add(1, std::memory_order_relaxed);
				}
			} else {
				r.sh_lag = -1.0;
			}
		}
	} else {
		r.sh_hold = -1.0;
		r.sh_lag = -1.0;
	}
	if (moved) {
		float x, z;
		point(line, place, x, z, hidden);
		pos = Vector3(x, height_, z);
	}
	if (drawn != r.sh_drawn || line != r.sh_line) {
		r.sh_line = line;
		r.sh_place = place;
		r.sh_drawn = drawn;
	}
}

bool BeltLinesDrawNative::relabel(int64_t a, int64_t b) {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	const bool ok = relabel_locked(uint64_t(a), uint64_t(b));
	const int64_t ct = cap_tick_.load(std::memory_order_acquire);
	if (ok && snap_on() && ct != INT64_MIN) {
		publish_snap_locked(ct);
	}
	return ok;
}

// (M2 D2) The engine's relabels of tick u (its undo record's list), each swapped once (rl_done_): a resync that lays the
// tick again, or a capture that looks back over ticks it holds, meets the same relabels and must not swap them back.
void BeltLinesDrawNative::apply_relabels(int64_t u) {
	if (!eng_) {
		return;
	}
	const Engine::TickUndo *U = eng_->undo_at(u);
	if (!U || U->relabels.empty()) {
		return;
	}
	std::vector<DoneRelabel> &done = rl_done_[u];
	for (size_t idx = 0; idx < U->relabels.size(); ++idx) {
		const auto &pr = U->relabels[idx];
		bool seen = false;
		for (const DoneRelabel &dr : done) {
			if (dr.a == pr.first && dr.b == pr.second) {
				seen = true;
				break;
			}
		}
		if (seen) {
			continue;
		}
		int32_t la = -1, lb = -1;
		if (idx < U->relabel_lines.size()) {
			la = U->relabel_lines[idx].first;
			lb = U->relabel_lines[idx].second;
		}
		relabel_locked(pr.first, pr.second, u);
		done.push_back(DoneRelabel{ pr.first, pr.second, la, lb });
	}
}

int32_t BeltLinesDrawNative::rec_line_locked(uint64_t uid) const {
	auto it = by_uid_.find(uid);
	if (it == by_uid_.end()) {
		return -1;
	}
	const ItemRec &rc = recs_[size_t(it->second)];
	for (size_t q = rc.hist.size(); q-- > 0;) {
		const int32_t blk = rc.hist[q].blk;
		if (blk >= 0 && size_t(blk) < blocks_.size()) {
			return blocks_[size_t(blk)].line;
		}
	}
	return -1;
}

void BeltLinesDrawNative::undo_relabels_after(int64_t r, const std::vector<uint8_t> *relay) {
	if (!relabel_resync_ || rl_done_.empty()) {
		return;
	}
	std::vector<int64_t> ticks;
	for (const auto &kv : rl_done_) {
		if (kv.first > r) {
			ticks.push_back(kv.first);
		}
	}
	if (ticks.empty()) {
		return;
	}
	std::sort(ticks.begin(), ticks.end());
	for (size_t ti = ticks.size(); ti-- > 0;) {
		const int64_t u = ticks[ti];
		auto it = rl_done_.find(u);
		if (it == rl_done_.end()) {
			continue;
		}
		std::vector<DoneRelabel> &vec = it->second;
		std::vector<uint8_t> keep(vec.size(), 1);
		size_t kept = vec.size();
		for (size_t i = vec.size(); i-- > 0;) {
			const DoneRelabel &dr = vec[i];
			const int32_t la = dr.la >= 0 ? dr.la : rec_line_locked(dr.a);
			const int32_t lb = dr.lb >= 0 ? dr.lb : rec_line_locked(dr.b);
			const bool match = !relay ||
					(la >= 0 && size_t(la) < relay->size() && (*relay)[size_t(la)] != 0) ||
					(lb >= 0 && size_t(lb) < relay->size() && (*relay)[size_t(lb)] != 0);
			if (match) {
				relabel_locked(dr.a, dr.b, INT64_MIN);
				auto clr = [&](uint64_t id) {
					auto fi = by_uid_.find(id);
					if (fi != by_uid_.end() && recs_[size_t(fi->second)].uid_from == u) {
						recs_[size_t(fi->second)].uid_from = INT64_MIN;
						recs_[size_t(fi->second)].prev_uid = 0;
						bump_line_gen(recs_[size_t(fi->second)].idx_line);
					}
				};
				clr(dr.a);
				clr(dr.b);
				st_relabel_undone_++;
				keep[i] = 0;
				kept--;
			}
		}
		if (kept == 0) {
			rl_done_.erase(it);
		} else if (kept < vec.size()) {
			std::vector<DoneRelabel> rem;
			rem.reserve(kept);
			for (size_t i = 0; i < vec.size(); ++i) {
				if (keep[i]) {
					rem.push_back(vec[i]);
				}
			}
			vec.swap(rem);
		}
	}
}

bool BeltLinesDrawNative::relabel_locked(uint64_t a, uint64_t b, int64_t at) {
	if (a == b) {
		return false;
	}
	auto ia = by_uid_.find(a);
	auto ib = by_uid_.find(b);
	const bool ha = ia != by_uid_.end(), hb = ib != by_uid_.end();
	if (!ha && !hb) {
		return false;
	}
	const bool track_prev = at != INT64_MIN && !provisional(a) && !provisional(b);
	auto note_prev = [&](ItemRec &rec, uint64_t old_uid) {
		if (track_prev) {
			if (at > rec.uid_from) {
				rec.prev_uid = old_uid;
				rec.uid_from = at;
			}
		} else if (at == INT64_MIN) {
			rec.prev_uid = 0;
			rec.uid_from = INT64_MIN;
		}
	};
	if (ha && hb) {
		const int32_t xa = ia->second, xb = ib->second;
		note_prev(recs_[size_t(xa)], a);
		note_prev(recs_[size_t(xb)], b);
		recs_[size_t(xa)].uid = b;
		recs_[size_t(xb)].uid = a;
		recs_[size_t(xa)].mod_seq = next_mod_seq_++;
		recs_[size_t(xb)].mod_seq = next_mod_seq_++;
		bump_line_gen(recs_[size_t(xa)].idx_line);
		bump_line_gen(recs_[size_t(xb)].idx_line);
		ia->second = xb;
		ib->second = xa;
		if (gpu_legacy_on()) {
			mark_gpu_rec_dirty(xa);
			mark_gpu_rec_dirty(xb);
		}
	} else if (ha) {
		const int32_t xa = ia->second;
		by_uid_.erase(ia);
		note_prev(recs_[size_t(xa)], a);
		recs_[size_t(xa)].uid = b;
		recs_[size_t(xa)].mod_seq = next_mod_seq_++;
		bump_line_gen(recs_[size_t(xa)].idx_line);
		by_uid_[b] = xa;
		if (gpu_legacy_on()) {
			mark_gpu_rec_dirty(xa);
		}
	} else {
		const int32_t xb = ib->second;
		by_uid_.erase(ib);
		note_prev(recs_[size_t(xb)], b);
		recs_[size_t(xb)].uid = a;
		recs_[size_t(xb)].mod_seq = next_mod_seq_++;
		bump_line_gen(recs_[size_t(xb)].idx_line);
		by_uid_[a] = xb;
		if (gpu_legacy_on()) {
			mark_gpu_rec_dirty(xb);
		}
	}
	st_relabels_++;
	return true;
}

namespace {

struct FrameGroupData {
	BeltLinesDrawNative *self;
	double drawn;
	int64_t t0;
	int32_t per;
};

void frame_group_task(void *p_userdata, uint32_t p_index) {
	FrameGroupData *d = static_cast<FrameGroupData *>(p_userdata);
	d->self->eval_chunk(int(p_index), d->drawn, d->t0, d->per);
}

struct SnapFrameGroupData {
	BeltLinesDrawNative *self;
	const BeltLinesDrawNative::EvalSnap *snap;
	const BeltLinesDrawNative::GeoSnap *gsnap;
	const BeltLinesDrawNative::FrameCfg *cfg;
	double drawn;
	int64_t t0;
	int32_t per;
};

void snap_frame_group_task(void *p_userdata, uint32_t p_index) {
	SnapFrameGroupData *d = static_cast<SnapFrameGroupData *>(p_userdata);
	d->self->eval_chunk_snap(int(p_index), *d->snap, d->gsnap, *d->cfg, d->drawn, d->t0, d->per);
}

} // namespace

// ------------------------------------------------------------------ lock-free draw snapshot (--belt-v2-draw-snap)

void BeltLinesDrawNative::sync_view_to_tables_locked() {
	std::lock_guard<std::mutex> vl(view_mx_);
	view_on_ = view_cfg_.view_on;
	for (int i = 0; i < 4; ++i) {
		view_[i] = view_cfg_.view[i];
	}
	height_ = view_cfg_.height;
	frame_lean_ = view_cfg_.frame_lean;
	back_hold_ = view_cfg_.back_hold;
	back_cap_ = view_cfg_.back_cap;
	back_hold_ticks_ = view_cfg_.back_hold_ticks;
	back_glide_ = view_cfg_.back_glide;
	back_slack_ = view_cfg_.back_slack;
	ease_on_ = view_cfg_.ease_on;
	ease_ticks_ = view_cfg_.ease_ticks;
	ease_snap_ = view_cfg_.ease_snap;
	skip_same_ = view_cfg_.skip_same;
	chunk_ = view_cfg_.chunk;
	threads_ = view_cfg_.threads;
	if (view_cfg_.lod_split != gpu_lod_split_ || view_cfg_.lod_d1 != gpu_lod_d1_ || view_cfg_.lod_d2 != gpu_lod_d2_ ||
			view_cfg_.lod_jit != gpu_lod_jit_) {
		gpu_lod_thresh_dirty_.store(true, std::memory_order_release);
	}
	gpu_lod_split_ = view_cfg_.lod_split;
	gpu_lod_anchor_ = view_cfg_.lod_anchor;
	gpu_lod_d1_ = view_cfg_.lod_d1;
	gpu_lod_d2_ = view_cfg_.lod_d2;
	gpu_lod_jit_ = view_cfg_.lod_jit;
	for (const auto &kv : view_kinds_mut_) {
		auto prev = kinds_.find(kv.first);
		const bool changed = prev == kinds_.end() || prev->second.variants != kv.second.variants ||
				prev->second.lift != kv.second.lift || prev->second.pile != kv.second.pile ||
				prev->second.turns != kv.second.turns;
		kinds_[kv.first] = kv.second;
		if (gpu_legacy_on() && changed) {
			mark_gpu_kind_dirty(kv.first);
		}
	}
}

void BeltLinesDrawNative::sync_tables_to_view_locked() {
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.view_on = view_on_;
	for (int i = 0; i < 4; ++i) {
		view_cfg_.view[i] = view_[i];
	}
	view_cfg_.height = height_;
	view_cfg_.frame_lean = frame_lean_;
	view_cfg_.back_hold = back_hold_;
	view_cfg_.back_cap = back_cap_;
	view_cfg_.back_hold_ticks = back_hold_ticks_;
	view_cfg_.back_glide = back_glide_;
	view_cfg_.back_slack = back_slack_;
	view_cfg_.ease_on = ease_on_;
	view_cfg_.ease_ticks = ease_ticks_;
	view_cfg_.ease_snap = ease_snap_;
	view_cfg_.skip_same = skip_same_;
	view_cfg_.chunk = chunk_;
	view_cfg_.threads = threads_;
	view_cfg_.lod_split = gpu_lod_split_;
	view_cfg_.lod_anchor = gpu_lod_anchor_;
	view_cfg_.lod_d1 = gpu_lod_d1_;
	view_cfg_.lod_d2 = gpu_lod_d2_;
	view_cfg_.lod_jit = gpu_lod_jit_;
	view_cfg_.lod_thresh_gen++;
	view_kinds_mut_ = kinds_;
	view_cfg_.kinds = std::make_shared<std::unordered_map<int32_t, KindInfo>>(view_kinds_mut_);
	view_cfg_.kinds_gen++;
}

void BeltLinesDrawNative::set_draw_snap(bool on) {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	apply_pending_locked();
	const bool was = draw_snap_.load(std::memory_order_acquire);
	if (on == was) {
		return;
	}
	const bool was_gpu_snap = snap_gpu_on();
	index_ok_ = false;
	if (!on) {
		sync_view_to_tables_locked();
		draw_snap_.store(false, std::memory_order_release);
		clear_snap_locked();
		drawn_key_ok_ = false;
		if (was_gpu_snap) {
			std::lock_guard<std::mutex> glk(gpu_frame_mx_);
			gpu_reset();
			gpu_snap_reset();
			gpu_mark_all_legacy_dirty_locked();
		}
		return;
	}
	sync_tables_to_view_locked();
	// Carry over any existing smoothing state if toggling on after frames were already drawn
	smooth_.resize(recs_.size());
	smooth_epoch_ = snap_epoch_;
	for (size_t i = 0; i < recs_.size(); ++i) {
		const ItemRec &r = recs_[i];
		if (r.live) {
			smooth_[i] = { r.rec_gen, r.sh_line, r.sh_place, r.sh_drawn, r.sh_hold, r.sh_lag };
		} else {
			smooth_[i] = SmoothState();
		}
	}
	draw_snap_.store(true, std::memory_order_release);
	snap_drawn_key_ok_ = false;
	if (snap_gpu_on()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		gpu_reset();
		gpu_snap_reset();
	}
	if (eng_ && snap_on()) {
		refresh_geo();
		const int64_t ct = cap_tick_.load(std::memory_order_acquire);
		if (ct != INT64_MIN) {
			publish_snap_locked(ct);
		} else {
			publish_geo_locked();
		}
	}
}

void BeltLinesDrawNative::clear_snap_locked() {
	std::shared_ptr<const EvalSnap> prev;
	std::shared_ptr<const TopoSnap> prev_topo;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		prev = std::move(published_snap_);
		prev_topo = std::move(published_topo_);
	}
	published_snap_ready_ = false;
	published_topo_gen_ = 0;
	published_snap_geo_epoch_ = -1;
	published_snap_piece_seq_ = -1;
}

void BeltLinesDrawNative::snap_prune_locked(int64_t t0) {
	if (!eng_) {
		return;
	}
	// 1. Prune item histories to t0 - 1 and free dead records whose leaving entry is < t0 - 1.
	for (size_t i = 0; i < recs_.size(); ++i) {
		ItemRec &r = recs_[i];
		if (!r.live) {
			continue;
		}
		size_t drop = 0;
		while (drop + 1 < r.hist.size() && r.hist[drop + 1].from <= t0 - 1) {
			drop++;
		}
		if (drop > 0) {
			r.hist.erase_front(drop);
			rec_update_line_index(int32_t(i));
		}
		if (r.hist.size() == 1 && r.hist[0].blk < 0 && r.hist[0].from < t0 - 1) {
			bump_line_gen(r.idx_line);
			rec_remove_line_index(int32_t(i));
			r.live = false;
			live_recs_count_--;
			by_uid_.erase(r.uid);
			rec_free_.push_back(int32_t(i));
		}
	}
	ghosts_prune_locked(t0);
	// 2. Prune dead blocks (< t0 - 2) and old keyframes (<= t0 - 1).
	for (size_t i = 0; i < blocks_.size(); ++i) {
		DBlock &b = blocks_[i];
		if (!b.live) {
			continue;
		}
		if (b.dead >= 0 && b.dead < t0 - 2) {
			bump_line_gen(b.line);
			mark_retired_line(b.line);
			block_set_line_index(int32_t(i), -1);
			b.live = false;
			live_blocks_count_--;
			b.kf.clear();
			retired_pending_ = true;
			blk_free_.push_back(int32_t(i));
			continue;
		}
		size_t drop = 0;
		while (drop + 1 < b.kf.size() && b.kf[drop + 1].t <= t0 - 1) {
			drop++;
		}
		if (drop > 0) {
			b.kf.erase(b.kf.begin(), b.kf.begin() + drop);
		}
	}
	// 3. Consolidate multi-segment groups LAST (matching legacy frame()) so newly retired blocks get
	// b.dead = t0 - 1 and retain their 2-tick grace window until t0 + 2 for items that left the block at t0 + 1.
	{
		const int64_t tc = now_us();
		consolidate(t0);
		st_ph_cons_ += now_us() - tc;
		st_ph_cons_n_++;
	}
	snap_pruned_t0_ = t0;
	pruned_t0_ = t0;
}

std::shared_ptr<BeltLinesDrawNative::GeoSnap> BeltLinesDrawNative::build_geo_snap_locked() {
	std::shared_ptr<GeoSnap> dst;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		for (int i = 0; i < 3; ++i) {
			if (!geo_pool_[i]) {
				geo_pool_[i] = std::make_shared<GeoSnap>();
			}
			if (geo_pool_[i].use_count() == 1) {
				std::atomic_thread_fence(std::memory_order_acquire);
				dst = geo_pool_[i];
				break;
			}
		}
	}
	if (!dst) {
		dst = std::make_shared<GeoSnap>();
	}
	dst->geo = geo_;
	for (const GhostLine &G : ghosts_) {
		if (G.live) {
			dst->geo.insert(dst->geo.end(), G.geos.begin(), G.geos.end());
		}
	}
	dst->geo_gen = geo_gen_;
	dst->geo_epoch = geo_epoch_seen_;
	return dst;
}

void BeltLinesDrawNative::publish_geo_locked() {
	std::shared_ptr<GeoSnap> dst = build_geo_snap_locked();
	std::shared_ptr<const GeoSnap> prev;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		prev = std::move(published_geo_);
		published_geo_ = std::move(dst);
	}
	published_geo_gen_ = geo_gen_;
	lay_geo_check_locked();
}

void BeltLinesDrawNative::publish_snap_locked(int64_t snap_tick) {
	if (!eng_) {
		return;
	}
	const int64_t t_snap0 = now_us();
	std::shared_ptr<EvalSnap> dst;
	std::shared_ptr<const TopoSnap> topo_cur;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		topo_cur = published_topo_;
		for (int i = 0; i < 4; ++i) {
			if (!snap_pool_[i]) {
				snap_pool_[i] = std::make_shared<EvalSnap>();
			}
			if (snap_pool_[i].use_count() == 1) {
				std::atomic_thread_fence(std::memory_order_acquire);
				dst = snap_pool_[i];
				break;
			}
		}
	}
	if (!dst) {
		dst = std::make_shared<EvalSnap>();
	}
	const Engine &E = *eng_;
	const size_t NL = E.lines.size();
	const int64_t cur_patch_seq = int64_t(E.stats.patches) ^ (int64_t(E.stats.patch_fallbacks) << 32);

	// 1. Rebuild TopoSnap ONLY when topology/ghosts/patch_seq/geo_epoch changed.
	const bool need_topo = !topo_cur || published_topo_gen_ != topo_gen_ ||
			topo_cur->patch_seq != cur_patch_seq || topo_cur->geo_epoch != geo_epoch_seen_ ||
			size_t(topo_cur->ghost_base) != NL;
	std::shared_ptr<TopoSnap> tdst;
	if (need_topo) {
		{
			std::lock_guard<std::mutex> sl(snap_mx_);
			for (int i = 0; i < 3; ++i) {
				if (!topo_pool_[i]) {
					topo_pool_[i] = std::make_shared<TopoSnap>();
				}
				if (topo_pool_[i].use_count() == 1) {
					std::atomic_thread_fence(std::memory_order_acquire);
					tdst = topo_pool_[i];
					break;
				}
			}
		}
		if (!tdst) {
			tdst = std::make_shared<TopoSnap>();
		}
		tdst->topo_gen = topo_gen_;
		tdst->geo_epoch = geo_epoch_seen_;
		tdst->patch_seq = cur_patch_seq;
		tdst->lines.resize(NL);
		tdst->pieces.clear();
		uint64_t key = 1469598103934665603ull;
		auto mix = [&key](uint64_t v) { key = (key ^ v) * 1099511628211ull; };
		mix(uint64_t(NL));
		for (size_t li = 0; li < NL; ++li) {
			const Line &L = E.lines[li];
			mix(uint64_t(L.pieces.size()));
			mix(L.pieces.empty() ? 0u : uint64_t(uint32_t(L.pieces.front())));
			TopoLine &tl = tdst->lines[li];
			tl.speed = L.speed;
			mix(uint64_t(uint32_t(L.speed)) << 32); // (the lines table holds the speed's blend limit)
			tl.length = L.length;
			tl.p_off = uint32_t(tdst->pieces.size());
			tl.p_n = uint32_t(L.pieces.size());
			for (int32_t pi : L.pieces) {
				const Piece &P = E.pieces[size_t(pi)];
				tdst->pieces.push_back({ pi, P.off, P.length });
			}
		}
		tdst->ghost_base = int32_t(NL);
		tdst->ghost_slot.assign(ghosts_.size(), -1);
		int32_t gpi = int32_t(geo_.size());
		for (size_t g = 0; g < ghosts_.size(); ++g) {
			const GhostLine &G = ghosts_[g];
			if (!G.live) {
				continue;
			}
			tdst->ghost_slot[g] = int32_t(tdst->lines.size());
			mix(uint64_t(G.pieces.size()) | (uint64_t(1) << 40));
			mix(uint64_t(uint32_t(gpi)));
			TopoLine tl;
			tl.speed = G.speed;
			mix(uint64_t(uint32_t(G.speed)) << 32);
			tl.length = G.length;
			tl.p_off = uint32_t(tdst->pieces.size());
			tl.p_n = uint32_t(G.pieces.size());
			tdst->lines.push_back(tl);
			for (const SnapPiece &p : G.pieces) {
				tdst->pieces.push_back({ gpi + p.piece_id, p.off, p.len });
			}
			gpi += int32_t(G.geos.size());
		}
		tdst->struct_key = key;
		tdst->net = live_ ? build_live_net_locked() : nullptr;
		topo_cur = tdst;
	}

	const TopoSnap &topo = *topo_cur;
	const size_t NLT = topo.lines.size();
	dst->topo = topo_cur;
	dst->epoch = snap_epoch_;
	dst->gen = ++snap_gen_;
	dst->cap_tick = snap_tick;
	dst->max_rec_idx = int32_t(recs_.size());
	dst->lines.resize(NLT);
	for (size_t li = 0; li < NL; ++li) {
		const Line &L = E.lines[li];
		SnapLine &sl = dst->lines[li];
		sl.r_off = 0;
		sl.r_n = 0;
		// A sleeping, completely packed straight line can shift towards its
		// front only by the free distance there. Keep this bound from the
		// last captured movement onwards, never for earlier frames of a delayed clock.
		sl.packed_front = -1;
		sl.packed_since = 0;
		if (!L.awake && L.blocks.size() == 1 && L.count() >= 2) {
			const Block &b = L.blocks.front();
			if (!b.n_gt && !b.n_lt && b.count * GAP == L.length && b.place >= 0 && b.place < GAP) {
				bool straight = true;
				for (int32_t pi : L.pieces) {
					if (E.pieces[size_t(pi)].shape != SHAPE_STRAIGHT) {
						straight = false;
						break;
					}
				}
				if (straight) {
					sl.packed_front = b.place;
					sl.packed_since = L.born;
				}
			}
		}
	}
	for (size_t li = NL; li < NLT; ++li) {
		dst->lines[li] = SnapLine();
	}
	dst->line_mod_gen.assign(NLT, 0);
	const size_t copy_gen_n = std::min(NL, line_mod_gen_.size());
	for (size_t li = 0; li < copy_gen_n; ++li) {
		dst->line_mod_gen[li] = line_mod_gen_[li];
	}

	// 2. Blocks and flat keyframes (same block index space as blocks_).
	const size_t NB = blocks_.size();
	dst->blocks.resize(NB);
	dst->kfs.clear();
	for (size_t bi = 0; bi < NB; ++bi) {
		const DBlock &b = blocks_[bi];
		SnapBlock &sb = dst->blocks[bi];
		if (!b.live) {
			sb.blk_gen = 0;
			sb.mod_seq = 0;
			sb.line = -1;
			sb.kf_off = 0;
			sb.kf_n = 0;
			continue;
		}
		sb.blk_gen = b.blk_gen;
		sb.mod_seq = b.mod_seq;
		sb.line = b.line;
		if (b.line >= GHOST_LINE) {
			const size_t g = size_t(b.line - GHOST_LINE);
			sb.line = g < topo.ghost_slot.size() ? topo.ghost_slot[g] : -1;
		}
		// Undo stamps are cleared by scoped rewinds. Use the drawing's
		// own motion history to bound the delayed frame instead.
		if (b.dead < 0 && !b.kf.empty() && sb.line >= 0 && size_t(sb.line) < NL) {
			SnapLine &sl = dst->lines[size_t(sb.line)];
			if (sl.packed_front >= 0) {
				sl.packed_since = std::max(sl.packed_since, b.kf.back().t);
			}
		}
		sb.kf_off = uint32_t(dst->kfs.size());
		sb.kf_n = uint32_t(b.kf.size());
		dst->kfs.insert(dst->kfs.end(), b.kf.begin(), b.kf.end());
	}

	// 3. Flattened POD entries, items, and single-pass per-line CSR (preserving recs_ order).
	dst->items.clear();
	dst->entries.clear();
	snap_counts_.assign(NLT, 0);
	snap_tmp_ls_.clear();
	snap_tmp_ln_.clear();
	int32_t ls[HISTORY_CAP];
	for (size_t i = 0; i < recs_.size(); ++i) {
		const ItemRec &r = recs_[i];
		if (!r.live || r.hist.empty()) {
			continue;
		}
		int n = 0;
		for (size_t k = 0; k < r.hist.size(); ++k) {
			const int32_t b = r.hist[k].blk;
			if (b < 0 || size_t(b) >= NB) {
				continue;
			}
			const int32_t l = dst->blocks[size_t(b)].line;
			if (l < 0 || size_t(l) >= NLT) {
				continue;
			}
			bool seen = false;
			for (int q = 0; q < n && !seen; ++q) {
				seen = ls[q] == l;
			}
			if (!seen) {
				ls[n++] = l;
			}
		}
		if (n == 0) {
			continue;
		}
		SnapItem si;
		si.uid = r.uid;
		si.prev_uid = r.prev_uid;
		si.uid_from = r.uid_from;
		si.rec_gen = r.rec_gen;
		si.mod_seq = r.mod_seq;
		si.rec_idx = int32_t(i);
		si.kind = r.kind;
		si.stack = r.stack;
		si.hist_off = uint32_t(dst->entries.size());
		si.hist_n = uint8_t(r.hist.size());
		for (uint8_t k = 0; k < r.hist.size(); ++k) {
			dst->entries.push_back(r.hist[k]);
		}
		dst->items.push_back(si);
		snap_tmp_ln_.push_back(uint32_t(n));
		for (int q = 0; q < n; ++q) {
			snap_tmp_ls_.push_back(ls[q]);
			snap_counts_[size_t(ls[q])]++;
			SnapLine &sl = dst->lines[size_t(ls[q])];
			if (sl.packed_front >= 0 && r.hist.back().from > sl.packed_since) {
				const Entry &last = r.hist.back();
				if (last.blk >= 0 && size_t(last.blk) < NB && dst->blocks[size_t(last.blk)].line == ls[q]) {
					sl.packed_since = last.from;
				}
			}
		}
	}
	uint32_t total_lr = 0;
	for (size_t li = 0; li < NLT; ++li) {
		dst->lines[li].r_off = total_lr;
		dst->lines[li].r_n = uint32_t(snap_counts_[li]);
		snap_counts_[li] = int32_t(total_lr);
		total_lr += dst->lines[li].r_n;
	}
	dst->lr.resize(total_lr);
	size_t ls_cursor = 0;
	for (size_t si = 0; si < dst->items.size(); ++si) {
		const uint32_t n = snap_tmp_ln_[si];
		for (uint32_t q = 0; q < n; ++q) {
			const int32_t li = snap_tmp_ls_[ls_cursor++];
			dst->lr[size_t(snap_counts_[size_t(li)]++)] = int32_t(si);
		}
	}

	// 4. If geometry also changed (including a patch_keep piece_seq change or epoch-changing rebuild),
	// build GeoSnap and publish EvalSnap (+ TopoSnap if rebuilt) atomically under snap_mx_.
	std::shared_ptr<GeoSnap> gdst;
	const bool need_geo = (geo_gen_ != published_geo_gen_) || (published_snap_geo_epoch_ != geo_epoch_seen_) ||
			(published_snap_piece_seq_ != geo_seq_);
	if (need_geo) {
		gdst = build_geo_snap_locked();
	}
	std::shared_ptr<const EvalSnap> prev_snap;
	std::shared_ptr<const TopoSnap> prev_topo;
	std::shared_ptr<const GeoSnap> prev_geo;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		prev_snap = std::move(published_snap_);
		published_snap_ = std::move(dst);
		if (tdst) {
			prev_topo = std::move(published_topo_);
			published_topo_ = std::move(tdst);
		}
		if (gdst) {
			prev_geo = std::move(published_geo_);
			published_geo_ = std::move(gdst);
		}
	}
	if (need_topo) {
		published_topo_gen_ = topo_gen_;
	}
	if (need_geo) {
		published_geo_gen_ = geo_gen_;
	}
	published_snap_geo_epoch_ = geo_epoch_seen_;
	published_snap_piece_seq_ = geo_seq_;
	published_snap_ready_ = true;
	if (need_geo) {
		lay_geo_check_locked();
	}
	st_snap_publishes_.fetch_add(1, std::memory_order_relaxed);
	st_snap_us_.fetch_add(now_us() - t_snap0, std::memory_order_relaxed);
}

const BeltLinesDrawNative::Entry *BeltLinesDrawNative::entry_at_hist(const Hist &h, int64_t t) {
	for (size_t i = h.size(); i-- > 0;) {
		if (h[i].from <= t) {
			return &h[i];
		}
	}
	return nullptr;
}

int32_t BeltLinesDrawNative::place_at_snap(const EvalSnap &snap, const SnapBlock &b, int64_t t) {
	if (b.kf_n == 0) {
		return 0;
	}
	const KF *kfs = snap.kfs.data() + b.kf_off;
	uint32_t i = b.kf_n - 1;
	while (i > 0 && kfs[i].t > t) {
		--i;
	}
	const KF &f = kfs[i];
	if (t <= f.t) {
		return f.p;
	}
	return f.p + f.v * int32_t(t - f.t);
}

int32_t BeltLinesDrawNative::piece_at_snap(const EvalSnap &snap, const SnapLine &L, int32_t d) {
	return -1;
}

int32_t BeltLinesDrawNative::piece_at_topo(const TopoSnap &topo, const TopoLine &L, int32_t d) {
	const SnapPiece *ps = topo.pieces.data() + L.p_off;
	int32_t lo = 0, hi = int32_t(L.p_n) - 1, best = -1;
	while (lo <= hi) {
		int32_t m = (lo + hi) / 2;
		if (ps[m].off <= d) {
			best = m;
			lo = m + 1;
		} else {
			hi = m - 1;
		}
	}
	return best;
}

void BeltLinesDrawNative::point_snap(const EvalSnap &snap, const GeoSnap *gsnap, int32_t line, double place, float &x, float &z, bool &hidden) {
	hidden = false;
	const TopoSnap *topo = snap.topo.get();
	if (!topo || line < 0 || size_t(line) >= topo->lines.size()) {
		x = float(-place / 256.0);
		z = float(line);
		return;
	}
	const TopoLine &L = topo->lines[size_t(line)];
	int32_t p_local = piece_at_topo(*topo, L, int32_t(std::floor(place)));
	if (p_local < 0) {
		p_local = L.p_n > 0 ? 0 : -1;
	}
	const int32_t pi = p_local >= 0 ? topo->pieces[size_t(L.p_off + uint32_t(p_local))].piece_id : -1;
	if (pi < 0 || !gsnap || size_t(pi) >= gsnap->geo.size() || !gsnap->geo[size_t(pi)].has) {
		x = float(-place / 256.0);
		z = float(line);
		return;
	}
	const SnapPiece &P = topo->pieces[size_t(L.p_off + uint32_t(p_local))];
	const Geo &g = gsnap->geo[size_t(pi)];
	hidden = g.hidden;
	double f = (place - P.off) / double(std::max(P.len, 1));
	f = std::min(std::max(f, 0.0), 1.0);
	const double s = f * double(g.n - 1);
	int i = std::min(int(s), g.n - 2);
	const float w = float(s - i);
	x = g.x[i] + (g.x[i + 1] - g.x[i]) * w;
	z = g.z[i] + (g.z[i + 1] - g.z[i]) * w;
}

int32_t BeltLinesDrawNative::snap_blend_limit(const EvalSnap &snap, int32_t line) {
	return blend_limit_for(snap.topo && line >= 0 && size_t(line) < snap.topo->lines.size() ? snap.topo->lines[size_t(line)].speed : 0);
}

bool BeltLinesDrawNative::eval_item_snap(const EvalSnap &snap, const GeoSnap *gsnap, float height, const SnapItem &it, double drawn, Vector3 &pos, int32_t &line, double &place, bool &hidden) {
	const int64_t t0 = int64_t(std::floor(drawn));
	const double f = drawn - double(t0);
	const Entry *e0 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0));
	if (!e0 || e0->blk < 0 || size_t(e0->blk) >= snap.blocks.size()) {
		return false;
	}
	const SnapBlock &b0 = snap.blocks[size_t(e0->blk)];
	line = b0.line;
	if (line < 0 || size_t(line) >= snap.lines.size()) {
		return false;
	}
	const int32_t p0 = place_at_snap(snap, b0, t0) + e0->off;
	const Entry *e1 = f > 0.0 ? skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0 + 1)) : nullptr;
	float x, z;
	hidden = false;
	if (e1 && e1->blk >= 0 && size_t(e1->blk) < snap.blocks.size() && snap.blocks[size_t(e1->blk)].line >= 0 &&
			size_t(snap.blocks[size_t(e1->blk)].line) < snap.lines.size()) {
		const SnapBlock &b1 = snap.blocks[size_t(e1->blk)];
		const int32_t p1 = place_at_snap(snap, b1, t0 + 1) + e1->off;
		const int32_t step = std::abs(p1 - p0);
		const int32_t limit = snap_blend_limit(snap, line);
		if (b1.line == b0.line && step_blends(p0, p1, limit)) {
			place = double(p0) + double(p1 - p0) * f;
			point_snap(snap, gsnap, line, place, x, z, hidden);
		} else if (b1.line == b0.line && step <= BLEND_FAR) {
			place = double(p0);
			point_snap(snap, gsnap, line, place, x, z, hidden);
		} else {
			float x1, z1;
			bool h1;
			point_snap(snap, gsnap, line, double(p0), x, z, hidden);
			point_snap(snap, gsnap, b1.line, double(p1), x1, z1, h1);
			const int32_t gb = snap.ghost_base();
			const bool ghost_edge = (b0.line >= gb || b1.line >= gb) && b1.line != b0.line;
			if (ghost_edge || (b1.line == b0.line ? same_line_jump_far(x, z, x1, z1, limit) : jump_far(x, z, x1, z1))) {
				if (!draw_jump_hold_.load(std::memory_order_relaxed) && (ghost_edge || draw_jump_.load(std::memory_order_relaxed) > 0.0f) && f >= 0.5) { // (v2-rebuild-frame) far apart: hold t0 when jump_hold on, else nearer tick
					x = x1;
					z = z1;
					hidden = h1;
				}
			} else {
				x += (x1 - x) * float(f);
				z += (z1 - z) * float(f);
				hidden = hidden && h1;
			}
			place = -1.0;
		}
	} else {
		place = double(p0);
		point_snap(snap, gsnap, line, place, x, z, hidden);
	}
	pos = Vector3(x, height, z);
	return true;
}

bool BeltLinesDrawNative::eval_item_place_snap(const EvalSnap &snap, const SnapItem &it, double drawn,
		int32_t &line, double &place, const Entry *&out_e0, const Entry *&out_e1, int32_t &out_p0, int32_t &out_p1) {
	const int64_t t0 = int64_t(std::floor(drawn));
	const double f = drawn - double(t0);
	const Entry *e0 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0));
	out_e0 = e0;
	out_e1 = nullptr;
	if (!e0 || e0->blk < 0 || size_t(e0->blk) >= snap.blocks.size()) {
		return false;
	}
	const SnapBlock &b0 = snap.blocks[size_t(e0->blk)];
	line = b0.line;
	if (line < 0 || size_t(line) >= snap.lines.size()) {
		return false;
	}
	const int32_t p0 = place_at_snap(snap, b0, t0) + e0->off;
	out_p0 = p0;
	out_p1 = p0;
	const Entry *e1 = f > 0.0 ? skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0 + 1)) : nullptr;
	out_e1 = e1;
	if (e1 && e1->blk >= 0 && size_t(e1->blk) < snap.blocks.size() && snap.blocks[size_t(e1->blk)].line >= 0 &&
			size_t(snap.blocks[size_t(e1->blk)].line) < snap.lines.size()) {
		const SnapBlock &b1 = snap.blocks[size_t(e1->blk)];
		const int32_t p1 = place_at_snap(snap, b1, t0 + 1) + e1->off;
		out_p1 = p1;
		const int32_t step = std::abs(p1 - p0);
		if (b1.line == b0.line && step_blends(p0, p1, snap_blend_limit(snap, line))) {
			place = double(p0) + double(p1 - p0) * f;
		} else if (b1.line == b0.line && step <= BLEND_FAR) {
			place = double(p0);
		} else {
			place = -1.0;
		}
	} else {
		place = double(p0);
	}
	return true;
}

bool BeltLinesDrawNative::snap_has_neighbor_conflict(const EvalSnap &snap, double drawn, int32_t line, double raw_place, double cand_place, bool is_hold,
		double prev_drawn, const FrameCfg *cfg) const {
	const SnapLine *sl = line >= 0 && size_t(line) < snap.lines.size() ? &snap.lines[size_t(line)] : nullptr;
	if (sl == nullptr || sl->r_n <= 1) {
		return false;
	}
	const int32_t line_speed = (snap.topo && size_t(line) < snap.topo->lines.size()) ? snap.topo->lines[size_t(line)].speed : 0;
	const int64_t t0 = int64_t(std::floor(drawn));
	const double frac = drawn - double(t0);
	const bool e_on = cfg ? cfg->ease_on : ease_on_;
	const double e_snap = std::min(cfg ? cfg->ease_snap : ease_snap_, 32.0);
	const double e_ticks = cfg ? cfg->ease_ticks : ease_ticks_;
	const bool has_gpu_rec = !gpu_rec_st_.empty();

	struct NeighborItemPos {
		double op;
		int32_t osi;
	};
	struct NeighborCache {
		uint64_t obj_id = 0;
		uint64_t epoch = 0;
		uint64_t gen = 0;
		double drawn = -1.0e30;
		std::unordered_map<int32_t, std::vector<NeighborItemPos>> lines;
	};
	static thread_local NeighborCache nc;
	const uint64_t oid = uint64_t(get_instance_id());
	if (nc.obj_id != oid || nc.epoch != snap.epoch || nc.gen != snap.gen || nc.drawn != drawn) {
		nc.obj_id = oid;
		nc.epoch = snap.epoch;
		nc.gen = snap.gen;
		nc.drawn = drawn;
		nc.lines.clear();
	}
	auto cit = nc.lines.find(line);
	if (cit == nc.lines.end()) {
		std::vector<NeighborItemPos> &vec = nc.lines[line];
		vec.reserve(sl->r_n);
		for (uint32_t q = 0; q < sl->r_n; ++q) {
			const int32_t osi = snap.lr[size_t(sl->r_off + q)];
			if (osi < 0 || size_t(osi) >= snap.items.size()) {
				continue;
			}
			const SnapItem &oit = snap.items[size_t(osi)];
			const Entry *oe0 = skip_dead_snap_item(snap, oit, entry_at_snap_item(snap, oit, t0));
			if (!oe0 || oe0->blk < 0 || size_t(oe0->blk) >= snap.blocks.size()) {
				continue;
			}
			const SnapBlock &ob0 = snap.blocks[size_t(oe0->blk)];
			if (ob0.line != line) {
				continue;
			}
			double op = double(place_at_snap(snap, ob0, t0)) + double(oe0->off);
			if (frac > 0.0) {
				const Entry *oe1 = skip_dead_snap_item(snap, oit, entry_at_snap_item(snap, oit, t0 + 1));
				if (oe1 && oe1->blk >= 0 && size_t(oe1->blk) < snap.blocks.size()) {
					const SnapBlock &ob1 = snap.blocks[size_t(oe1->blk)];
					if (ob1.line == line) {
						const double op1 = double(place_at_snap(snap, ob1, t0 + 1)) + double(oe1->off);
						if (!blend_limit_.load(std::memory_order_relaxed) || step_blends(op, op1, blend_limit_for(line_speed))) {
							op = op + (op1 - op) * frac;
						}
					}
				}
			}
			vec.push_back({ op, osi });
		}
		std::sort(vec.begin(), vec.end(), [](const NeighborItemPos &a, const NeighborItemPos &b) {
			return a.op < b.op;
		});
		cit = nc.lines.find(line);
	}
	const std::vector<NeighborItemPos> &vec = cit->second;
	const double lo_q = is_hold
			? (std::min(raw_place - double(GAP + 2), cand_place - double(GAP)) - 1.0)
			: (std::min(raw_place, cand_place - double(GAP) - e_snap) - 1.0);
	const double hi_q = std::max(raw_place, cand_place + double(GAP)) + 1.0;
	auto it = std::lower_bound(vec.begin(), vec.end(), lo_q, [](const NeighborItemPos &a, double v) {
		return a.op < v;
	});
	for (; it != vec.end() && it->op <= hi_q; ++it) {
		const double op = it->op;
		if (std::abs(op - raw_place) <= 1e-3) {
			continue;
		}
		const SnapItem &oit = snap.items[size_t(it->osi)];
		if (is_hold) {
			if ((op < raw_place && (raw_place - op) <= double(GAP + 2)) || std::abs(cand_place - op) < double(GAP) - 0.5) {
				return true;
			}
		} else {
			double op_eff = op;
			if (e_on && line_speed > 0) {
				if (has_gpu_rec && oit.rec_idx >= 0 && size_t(oit.rec_idx) < gpu_rec_st_.size()) {
					const SmoothState osm = gpu_snap_reconstruct_prev_sm(oit.rec_idx, oit.rec_gen, gpu_snap_stamp_);
					if (osm.sh_line == line && osm.sh_drawn == drawn) {
						op_eff = osm.sh_place;
					} else if (osm.sh_line == line && drawn > osm.sh_drawn && drawn - osm.sh_drawn < 30.0) {
						const double o_allow = 2.0 * double(line_speed) * (drawn - osm.sh_drawn);
						const double o_fwd = osm.sh_place - op;
						const double o_lag = (osm.sh_lag < 0.0) ? osm.sh_drawn : osm.sh_lag;
						const bool o_packed_occ = (sl->packed_front >= 0 && drawn >= double(sl->packed_since) &&
								o_fwd - o_allow >= GAP - sl->packed_front);
						if (!o_packed_occ && o_fwd > o_allow && o_fwd <= e_snap && drawn - o_lag <= e_ticks) {
							op_eff = osm.sh_place - o_allow;
						}
					}
				} else if (!has_gpu_rec && oit.rec_idx >= 0 && size_t(oit.rec_idx) < smooth_prev_.size() &&
						smooth_prev_[size_t(oit.rec_idx)].gen == oit.rec_gen) {
					const SmoothState &osm = smooth_prev_[size_t(oit.rec_idx)];
					if (osm.sh_line == line && osm.sh_drawn == drawn) {
						op_eff = osm.sh_place;
					} else if (osm.sh_line == line && drawn > osm.sh_drawn && drawn - osm.sh_drawn < 30.0) {
						const double o_allow = 2.0 * double(line_speed) * (drawn - osm.sh_drawn);
						const double o_fwd = osm.sh_place - op;
						const double o_lag = (osm.sh_lag < 0.0) ? osm.sh_drawn : osm.sh_lag;
						const bool o_packed_occ = (sl->packed_front >= 0 && drawn >= double(sl->packed_since) &&
								o_fwd - o_allow >= GAP - sl->packed_front);
						if (!o_packed_occ && o_fwd > o_allow && o_fwd <= e_snap && drawn - o_lag <= e_ticks) {
							op_eff = osm.sh_place - o_allow;
						}
					}
				} else if (!has_gpu_rec && prev_drawn > -1.0e20 && drawn > prev_drawn && drawn - prev_drawn < 30.0) {
					int32_t opline = -1, opp0 = 0, opp1 = 0;
					double op_prev = -1.0;
					const Entry *pe0 = nullptr, *pe1 = nullptr;
					if (eval_item_place_snap(snap, oit, prev_drawn, opline, op_prev, pe0, pe1, opp0, opp1) &&
							opline == line && op_prev >= 0.0) {
						const double o_allow = 2.0 * double(line_speed) * (drawn - prev_drawn);
						const double o_fwd = op_prev - op;
						const bool o_packed_occ = (sl->packed_front >= 0 && drawn >= double(sl->packed_since) &&
								o_fwd - o_allow >= GAP - sl->packed_front);
						if (!o_packed_occ && o_fwd > o_allow && o_fwd <= e_snap && drawn - prev_drawn <= e_ticks) {
							op_eff = op_prev - o_allow;
						}
					}
				}
			}
			if (op > raw_place) {
				if (cand_place > op_eff - (double(GAP) - 0.5)) {
					return true;
				}
			} else if (std::abs(cand_place - op_eff) < double(GAP) - 0.5) {
				return true;
			}
		}
	}
	return false;
}

bool BeltLinesDrawNative::hold_back_step(SmoothState &sm, const EvalSnap &snap, const FrameCfg &cfg, double drawn, int32_t line, double &place, bool place_valid) {
	if (!place_valid || cfg.smooth_mode == SMOOTH_OFF) {
		sm.sh_line = place_valid ? line : -1;
		sm.sh_place = place_valid ? place : -1.0;
		sm.sh_drawn = place_valid ? drawn : -1.0e30;
		sm.sh_hold = -1.0;
		sm.sh_lag = -1.0;
		return false;
	}
	const bool strict = (cfg.smooth_mode == SMOOTH_STRICT);
	const double eff_back_cap = strict ? std::min(cfg.back_cap, 16.0) : cfg.back_cap;
	const double eff_hold_ticks = strict ? std::min(cfg.back_hold_ticks, 6.0) : cfg.back_hold_ticks;
	const double eff_ease_snap = strict ? std::min(cfg.ease_snap, 32.0) : cfg.ease_snap;
	const SnapLine *sl = line >= 0 && size_t(line) < snap.lines.size() ? &snap.lines[size_t(line)] : nullptr;
	bool moved = false;
	if (line == sm.sh_line && drawn == sm.sh_drawn) {
		moved = place != sm.sh_place;
		place = sm.sh_place;
	} else if (line == sm.sh_line && drawn > sm.sh_drawn && drawn - sm.sh_drawn < 30.0) {
		const double raw_place = place;
		const double back = raw_place - sm.sh_place;
		// Holding just the corrected identities can overlap a neighbour
		// at one end of a packed group and open a hole at the other.
		const bool packed_conflict = sl && sl->packed_front >= 0 && drawn >= double(sl->packed_since) && back > sl->packed_front;
		if (cfg.back_hold && back > 0.0 && back <= eff_back_cap && !packed_conflict) {
			double np = sm.sh_place;
			if (cfg.back_slack > 0.0 && raw_place - np > cfg.back_slack) {
				np = std::min(raw_place - cfg.back_slack, np + cfg.back_glide * (drawn - sm.sh_drawn));
			}
			const double hold_since = (sm.sh_hold < 0.0) ? sm.sh_drawn : sm.sh_hold;
			if (drawn - hold_since > eff_hold_ticks) {
				np = std::min(raw_place, np + cfg.back_glide * (drawn - sm.sh_drawn));
			}
			if (!(strict && snap_has_neighbor_conflict(snap, drawn, line, raw_place, np, true, sm.sh_drawn, &cfg))) {
				sm.sh_lag = -1.0;
				sm.sh_hold = hold_since;
				place = np;
				moved = true;
				st_back_held_.fetch_add(1, std::memory_order_relaxed);
			} else {
				sm.sh_hold = -1.0;
				sm.sh_lag = -1.0;
			}
		} else {
			sm.sh_hold = -1.0;
			const double fwd = sm.sh_place - raw_place;
			double step = 0.0;
			if (cfg.ease_on && snap.topo && line >= 0 && size_t(line) < snap.topo->lines.size()) {
				step = double(snap.topo->lines[size_t(line)].speed);
			}
			const double allow = 2.0 * step * (drawn - sm.sh_drawn);
			if (cfg.ease_on && step > 0.0 && fwd > allow) {
				if (sm.sh_lag < 0.0) {
					sm.sh_lag = sm.sh_drawn;
				}
				const double cand_np = sm.sh_place - allow;
				// Easing a corrected plate behind its slot on a line with a neighbor
				// would draw it on its neighbour and expose/collide the slot.
				const bool packed_occ = sl && sl->packed_front >= 0 && drawn >= double(sl->packed_since) &&
						fwd - allow >= GAP - sl->packed_front;
				const bool occupied = packed_occ || (strict && snap_has_neighbor_conflict(snap, drawn, line, raw_place, cand_np, false, sm.sh_drawn, &cfg));
				if (occupied || fwd > eff_ease_snap || drawn - sm.sh_lag > cfg.ease_ticks) {
					st_ease_snaps_.fetch_add(1, std::memory_order_relaxed);
					sm.sh_lag = -1.0;
				} else {
					place = cand_np;
					moved = true;
					st_eased_.fetch_add(1, std::memory_order_relaxed);
				}
			} else {
				sm.sh_lag = -1.0;
			}
		}
	} else {
		sm.sh_hold = -1.0;
		sm.sh_lag = -1.0;
	}
	if (drawn != sm.sh_drawn || line != sm.sh_line) {
		sm.sh_line = line;
		sm.sh_place = place;
		sm.sh_drawn = drawn;
	}
	return moved;
}

void BeltLinesDrawNative::hold_back_snap(SmoothState &sm, const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, double drawn, int32_t line, double &place, Vector3 &pos, bool &hidden) {
	if (hold_back_step(sm, snap, cfg, drawn, line, place, place >= 0.0)) {
		float x, z;
		point_snap(snap, gsnap, line, place, x, z, hidden);
		pos = Vector3(x, cfg.height, z);
	}
}

void BeltLinesDrawNative::eval_chunk_snap(int c, const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg, double drawn, int64_t t0, int32_t per) {
	Chunk &ch = chunks_[size_t(c)];
	for (Chunk::Out &o : ch.outs) {
		o.data.clear();
		o.n = 0;
	}
	ch.frees.clear();
	ch.drawn = 0;
	const size_t lo = size_t(c) * size_t(per);
	const size_t hi = std::min(snap_evl_.size(), lo + size_t(per));
	int32_t last_kind = INT32_MIN;
	KindInfo ki;
	int32_t var_out[8];
	for (int32_t &v : var_out) {
		v = -1;
	}
	const bool no_yaw = beltn::item_max_yaw == 0.0;
	float pile_cs[MAX_PILE], pile_sn[MAX_PILE];
	for (int k = 0; k < MAX_PILE; ++k) {
		pile_cs[k] = float(std::cos(PILE_TURN * k));
		pile_sn[k] = float(std::sin(PILE_TURN * k));
	}
	const auto *kmap = cfg.kinds.get();
	for (size_t k = lo; k < hi; ++k) {
		const SnapItem &it = snap.items[size_t(snap_evl_[k])];
		const Entry *e0 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0));
		{
			const Entry *e1 = skip_dead_snap_item(snap, it, entry_at_snap_item(snap, it, t0 + 1));
			const int32_t l0 = (e0 && e0->blk >= 0 && size_t(e0->blk) < snap.blocks.size()) ? snap.blocks[size_t(e0->blk)].line : -1;
			const int32_t l1 = (e1 && e1->blk >= 0 && size_t(e1->blk) < snap.blocks.size()) ? snap.blocks[size_t(e1->blk)].line : -1;
			const bool d0 = l0 >= 0 && size_t(l0) < snap_drawn_.size() && snap_drawn_[size_t(l0)];
			const bool d1 = l1 >= 0 && size_t(l1) < snap_drawn_.size() && snap_drawn_[size_t(l1)];
			if (!d0 && !d1) {
				continue;
			}
		}
		Vector3 pos;
		int32_t line = -1;
		double place;
		bool hidden;
		if (!eval_item_snap(snap, gsnap, cfg.height, it, drawn, pos, line, place, hidden) || line < 0 ||
				size_t(line) >= snap_drawn_.size() || !snap_drawn_[size_t(line)]) {
			continue;
		}
		if (cfg.back_hold || cfg.ease_on) {
			SmoothState &sm = smooth_[size_t(it.rec_idx)];
			if (sm.gen != it.rec_gen) {
				sm = SmoothState();
				sm.gen = it.rec_gen;
			}
			hold_back_snap(sm, snap, gsnap, cfg, drawn, line, place, pos, hidden);
		}
		if (live_ && !live_take(c, snap, gsnap, cfg.height, it, e0 && e0->blk >= 0 ? e0->kind : it.kind,
				e0 && e0->blk >= 0 ? e0->stack : it.stack, drawn, line, place, pos, hidden)) {
			continue; // (--belt-playback=live)
		}
		if (hidden) {
			continue;
		}
		const int32_t active_kind = (e0 && e0->blk >= 0) ? e0->kind : it.kind;
		const int32_t active_stack = (e0 && e0->blk >= 0) ? e0->stack : it.stack;
		if (active_kind != last_kind) {
			last_kind = active_kind;
			if (kmap) {
				auto kit = kmap->find(active_kind);
				ki = kit == kmap->end() ? KindInfo() : kit->second;
			} else {
				ki = KindInfo();
			}
			for (int32_t &v : var_out) {
				v = -1;
			}
		}
		const int64_t var = ki.variants > 1 ? beltn::lattice_variant(int64_t(it.uid), 0, ki.variants) : 0;
		int32_t oi = var < 8 ? var_out[var] : -1;
		if (oi < 0) {
			const int64_t key = int64_t(active_kind) + var * VARIANT_STEP;
			for (size_t q = 0; q < ch.outs.size(); ++q) {
				if (ch.outs[q].key == key) {
					oi = int32_t(q);
					break;
				}
			}
			if (oi < 0) {
				oi = int32_t(ch.outs.size());
				ch.outs.emplace_back();
				ch.outs.back().key = key;
			}
			if (var < 8) {
				var_out[var] = oi;
			}
		}
		Chunk::Out &out = ch.outs[size_t(oi)];
		const int copies = std::max(1, std::min(active_stack, MAX_PILE));
		const uint32_t lh = beltn::lattice_hash(int64_t(it.uid), 17);
		const float jitter = float((lh >> 16) & 65535u) / 32767.5f - 1.0f;
		const double yaw = no_yaw ? 0.0 : beltn::yaw_for(int64_t(it.uid));
		const size_t at = out.data.size();
		out.data.resize(at + size_t(copies) * STRIDE);
		float *o = out.data.data() + at;
		for (int copy = 0; copy < copies; ++copy, o += STRIDE) {
			float cs = pile_cs[copy], sn = pile_sn[copy];
			if (!no_yaw) {
				const double turn = yaw + PILE_TURN * copy;
				cs = float(std::cos(turn));
				sn = float(std::sin(turn));
			}
			const float y = pos.y + ki.lift + ki.pile * float(copy);
			o[0] = cs;
			o[1] = 0.0f;
			o[2] = sn;
			o[3] = pos.x;
			o[4] = 0.0f;
			o[5] = 1.0f;
			o[6] = 0.0f;
			o[7] = y;
			o[8] = -sn;
			o[9] = 0.0f;
			o[10] = cs;
			o[11] = pos.z;
			o[12] = float(var) + (copy > 0 ? 128.0f : 0.0f);
			o[13] = jitter;
			o[14] = 0.0f;
			o[15] = SHOW_CLOCK;
			if (out.n == 0) {
				out.lo = out.hi = Vector3(pos.x, y, pos.z);
			} else {
				out.lo = Vector3(std::min(out.lo.x, pos.x), std::min(out.lo.y, y), std::min(out.lo.z, pos.z));
				out.hi = Vector3(std::max(out.hi.x, pos.x), std::max(out.hi.y, y), std::max(out.hi.z, pos.z));
			}
			out.n++;
		}
		ch.drawn++;
	}
}

bool BeltLinesDrawNative::update_view_hyst(const float raw[4], bool &has_prev, float q[4]) {
	constexpr float GRID = 4.0f;
	constexpr float MARGIN = 6.0f;
	if (has_prev) {
		const bool inside = raw[0] >= q[0] && raw[1] >= q[1] && raw[2] <= q[2] && raw[3] <= q[3];
		const float dx = (q[2] - q[0]) - (raw[2] - raw[0]);
		const float dz = (q[3] - q[1]) - (raw[3] - raw[1]);
		if (inside && dx <= 2.0f * (MARGIN + GRID) && dz <= 2.0f * (MARGIN + GRID)) {
			return false;
		}
	}
	q[0] = std::floor((raw[0] - MARGIN) / GRID) * GRID;
	q[1] = std::floor((raw[1] - MARGIN) / GRID) * GRID;
	q[2] = std::ceil((raw[2] + MARGIN) / GRID) * GRID;
	q[3] = std::ceil((raw[3] + MARGIN) / GRID) * GRID;
	has_prev = true;
	return true;
}

bool BeltLinesDrawNative::update_snap_drawn(const EvalSnap &snap, const GeoSnap *gsnap, const FrameCfg &cfg,
		const PackedInt64Array &lines, int64_t ggen, int64_t &culled_delta) {
	culled_delta = 0;
	if (!cfg.view_on) {
		snap_view_q_valid_ = false;
	} else {
		update_view_hyst(cfg.view, snap_view_q_valid_, snap_view_q_);
	}
	uint64_t key = 1469598103934665603ull;
	auto mix = [&key](uint64_t v) { key = (key ^ v) * 1099511628211ull; };
	if (cfg.frame_lean) {
		mix(snap.struct_key());
		mix(uint64_t(ggen));
		mix(uint64_t(lines.size()));
		for (int64_t i = 0; i < lines.size(); ++i) {
			mix(uint64_t(lines[i]));
		}
		mix(cfg.draw_sq_on ? 1u : 0u);
		if (cfg.draw_sq_on) {
			for (float f : cfg.draw_sq) {
				uint32_t bits;
				std::memcpy(&bits, &f, 4);
				mix(bits);
			}
		}
		mix(cfg.seam_hold_on ? 1u : 0u);
		mix(cfg.seam_outer_sq_on ? 1u : 0u);
		if (cfg.seam_hold_on && cfg.seam_outer_sq_on) {
			for (float f : cfg.seam_outer_sq) {
				uint32_t bits;
				std::memcpy(&bits, &f, 4);
				mix(bits);
			}
			mix(cfg.seam_ready_gen);
		}
		mix(cfg.view_on ? 1u : 0u);
		if (cfg.view_on) {
			for (float f : snap_view_q_) {
				uint32_t bits;
				std::memcpy(&bits, &f, 4);
				mix(bits);
			}
		}
	}
	const size_t n_lines = snap.lines.size();
	const bool use_draw_sq = lines.is_empty() && cfg.draw_sq_on && cfg.draw_sq[2] >= 0.0f;
	if (!use_draw_sq && lines_seq_guard_ && eng_ != nullptr) {
		const int64_t cur_patch_seq = int64_t(eng_->stats.patches) ^ (int64_t(eng_->stats.patch_fallbacks) << 32);
		if (cur_patch_seq != snap.patch_seq() && snap_drawn_valid_epoch_ == snap.epoch && snap_drawn_.size() == n_lines) {
			return false;
		}
	}
	if (cfg.frame_lean && snap_drawn_key_ok_ && key == snap_drawn_key_ && snap_drawn_.size() == n_lines) {
		snap_drawn_valid_epoch_ = snap.epoch;
		return false;
	}
	snap_drawn_key_ = key;
	snap_drawn_key_ok_ = cfg.frame_lean;
	if (!use_draw_sq) {
		snap_drawn_.assign(n_lines, lines.is_empty() ? 1 : 0);
		for (int64_t i = 0; i < lines.size(); ++i) {
			if (lines[i] >= 0 && size_t(lines[i]) < snap_drawn_.size()) {
				snap_drawn_[size_t(lines[i])] = 1;
			}
		}
	} else {
		const float sq_x0 = cfg.draw_sq[0] - cfg.draw_sq[2];
		const float sq_z0 = cfg.draw_sq[1] - cfg.draw_sq[2];
		const float sq_x1 = cfg.draw_sq[0] + cfg.draw_sq[2];
		const float sq_z1 = cfg.draw_sq[1] + cfg.draw_sq[2];
		const bool use_seam_hold = cfg.seam_hold_on && cfg.seam_outer_sq_on && cfg.seam_outer_sq[2] >= 0.0f;
		const float ox0 = cfg.seam_outer_sq[0] - cfg.seam_outer_sq[2];
		const float oz0 = cfg.seam_outer_sq[1] - cfg.seam_outer_sq[2];
		const float ox1 = cfg.seam_outer_sq[0] + cfg.seam_outer_sq[2];
		const float oz1 = cfg.seam_outer_sq[1] + cfg.seam_outer_sq[2];
		const std::vector<uint64_t> *ready_chunks = cfg.seam_ready_chunks.get();
		snap_drawn_.assign(n_lines, 0);
		const TopoSnap *topo = snap.topo.get();
		const size_t n_tlines = topo ? topo->lines.size() : 0;
		for (size_t li = 0; li < n_lines && li < n_tlines; ++li) {
			const TopoLine &sl = topo->lines[li];
			bool in = false;
			for (uint32_t q = 0; q < sl.p_n; ++q) {
				const int32_t pi = topo->pieces[size_t(sl.p_off + q)].piece_id;
				if (pi < 0 || !gsnap || size_t(pi) >= gsnap->geo.size() || !gsnap->geo[size_t(pi)].has) {
					in = true;
					break;
				}
				const Geo &g = gsnap->geo[size_t(pi)];
				if (g.x1 >= sq_x0 && g.x0 <= sq_x1 && g.z1 >= sq_z0 && g.z0 <= sq_z1) {
					in = true;
					break;
				}
				if (use_seam_hold && g.x1 >= ox0 && g.x0 <= ox1 && g.z1 >= oz0 && g.z0 <= oz1) {
					const float bx0 = std::max(g.x0, ox0);
					const float bx1 = std::min(g.x1, ox1);
					const float bz0 = std::max(g.z0, oz0);
					const float bz1 = std::min(g.z1, oz1);
					const int32_t cx0 = int32_t(std::floor(bx0 / 32.0f));
					const int32_t cx1 = int32_t(std::floor((bx1 > bx0 ? bx1 - 1e-4f : bx1) / 32.0f));
					const int32_t cz0 = int32_t(std::floor(bz0 / 32.0f));
					const int32_t cz1 = int32_t(std::floor((bz1 > bz0 ? bz1 - 1e-4f : bz1) / 32.0f));
					bool unready = false;
					for (int32_t cz = cz0; cz <= cz1 && !unready; ++cz) {
						for (int32_t cx = cx0; cx <= cx1; ++cx) {
							const uint64_t ck = (uint64_t(uint32_t(cx)) << 32) | uint64_t(uint32_t(cz));
							if (!ready_chunks || !std::binary_search(ready_chunks->begin(), ready_chunks->end(), ck)) {
								unready = true;
								break;
							}
						}
					}
					if (unready) {
						in = true;
						break;
					}
				}
			}
			if (in) {
				snap_drawn_[li] = 1;
			}
		}
	}
	for (size_t li = size_t(std::max<int32_t>(snap.ghost_base(), 0)); li < n_lines; ++li) {
		snap_drawn_[li] = 1; // (--belt-v2-gone-ghost) ghost lines: drawn wherever the view is
	}
	if (cfg.view_on) {
		const TopoSnap *topo = snap.topo.get();
		const size_t n_tlines = topo ? topo->lines.size() : 0;
		for (size_t li = 0; li < snap_drawn_.size() && li < n_tlines; ++li) {
			if (!snap_drawn_[li]) {
				continue;
			}
			bool in = false;
			const TopoLine &sl = topo->lines[li];
			for (uint32_t q = 0; q < sl.p_n; ++q) {
				const int32_t pi = topo->pieces[size_t(sl.p_off + q)].piece_id;
				if (pi < 0 || !gsnap || size_t(pi) >= gsnap->geo.size() || !gsnap->geo[size_t(pi)].has) {
					in = true;
					break;
				}
				const Geo &g = gsnap->geo[size_t(pi)];
				if (g.x1 >= snap_view_q_[0] && g.x0 <= snap_view_q_[2] && g.z1 >= snap_view_q_[1] && g.z0 <= snap_view_q_[3]) {
					in = true;
					break;
				}
			}
			if (!in) {
				snap_drawn_[li] = 0;
				culled_delta++;
			}
		}
	}
	snap_drawn_valid_epoch_ = snap.epoch;
	return true;
}

Array BeltLinesDrawNative::frame_snap(const PackedInt64Array &lines, double drawn) {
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
	std::shared_ptr<const EvalSnap> snap;
	std::shared_ptr<const GeoSnap> gsnap;
	{
		std::lock_guard<std::mutex> sl(snap_mx_);
		snap = published_snap_;
		gsnap = published_geo_;
	}
	Array changed;
	if (!snap) {
		return changed;
	}
	FrameCfg cfg;
	{
		std::lock_guard<std::mutex> vl(view_mx_);
		cfg = view_cfg_;
	}
	if (playback_covers(drawn)) { // (--belt-v2-playback)
		frame_t0_.store(int64_t(std::floor(drawn)), std::memory_order_release);
		return frame_playback(cfg, drawn);
	}
	const int64_t t_start = now_us();
	if (smooth_epoch_ != snap->epoch) {
		smooth_.clear();
		smooth_prev_.clear();
		smooth_epoch_ = snap->epoch;
		snap_drawn_key_ok_ = false;
	}
	if (int32_t(smooth_.size()) < snap->max_rec_idx) {
		smooth_.resize(size_t(snap->max_rec_idx));
	}
	if (cfg.smooth_mode != SMOOTH_OFF && (cfg.back_hold || cfg.ease_on)) {
		smooth_prev_ = smooth_;
	} else {
		smooth_prev_.clear();
	}
	if (cfg.view_clear_gen != cpu_view_clear_gen_) {
		snap_view_q_valid_ = false;
		view_q_valid_ = false;
		cpu_view_clear_gen_ = cfg.view_clear_gen;
	}
	const int64_t ggen = gsnap ? gsnap->geo_gen : 0;
	int64_t culled_delta = 0;
	const bool drawn_new = update_snap_drawn(*snap, gsnap.get(), cfg, lines, ggen, culled_delta);
	const int64_t t0 = int64_t(std::floor(drawn));
	frame_t0_.store(t0, std::memory_order_release);
	const int64_t t_eval = now_us();
	const int32_t per = std::max(256, cfg.chunk);
	if (drawn_new || snap_evl_gen_ != snap->gen) {
		snap_evl_gen_ = snap->gen;
		snap_evl_.clear();
		snap_evm_.assign(snap->items.size(), 0);
		for (size_t li = 0; li < snap_drawn_.size() && li < snap->lines.size(); ++li) {
			if (snap_drawn_[li]) {
				const SnapLine &sl = snap->lines[li];
				for (uint32_t q = 0; q < sl.r_n; ++q) {
					snap_evm_[size_t(snap->lr[size_t(sl.r_off + q)])] = 1;
				}
			}
		}
		for (size_t i = 0; i < snap_evm_.size(); ++i) {
			if (snap_evm_[i]) {
				snap_evl_.push_back(int32_t(i));
			}
		}
	}
	const size_t n_eval = snap_evl_.size();
	int n_chunks = int((n_eval + size_t(per) - 1) / size_t(per));
	if (chunks_.size() < size_t(n_chunks) + 1) {
		chunks_.resize(size_t(n_chunks) + 1);
	}
	if (live_) { // (--belt-playback=live)
		live_begin(*snap, drawn, size_t(n_chunks), t_start);
	}
	WorkerThreadPool *pool = cfg.threads ? WorkerThreadPool::get_singleton() : nullptr;
	if (pool != nullptr && n_chunks >= 2) {
		SnapFrameGroupData d{ this, snap.get(), gsnap.get(), &cfg, drawn, t0, per };
		WorkerThreadPool::GroupID gid = pool->add_native_group_task(&snap_frame_group_task, &d, n_chunks, -1, true,
				String("BeltLinesDrawNative.frame"));
		pool->wait_for_group_task_completion(gid);
	} else {
		for (int c = 0; c < n_chunks; ++c) {
			eval_chunk_snap(c, *snap, gsnap.get(), cfg, drawn, t0, per);
		}
	}
	if (live_) {
		live_end(gsnap.get(), cfg, size_t(n_chunks++)); // (playback's items: one chunk more)
	}
	const int64_t t_join = now_us();
	for (auto &kv : bufs_) {
		kv.second.n = 0;
	}
	int64_t drawn_n = 0;
	for (int c = 0; c < n_chunks; ++c) {
		Chunk &ch = chunks_[size_t(c)];
		drawn_n += ch.drawn;
		for (const Chunk::Out &o : ch.outs) {
			if (o.n == 0) {
				continue;
			}
			KeyBuf &kb = bufs_[o.key];
			if (kb.n == 0) {
				kb.lo = o.lo;
				kb.hi = o.hi;
			} else {
				kb.lo = Vector3(std::min(kb.lo.x, o.lo.x), std::min(kb.lo.y, o.lo.y), std::min(kb.lo.z, o.lo.z));
				kb.hi = Vector3(std::max(kb.hi.x, o.hi.x), std::max(kb.hi.y, o.hi.y), std::max(kb.hi.z, o.hi.z));
			}
			kb.n += o.n;
		}
	}
	int64_t same_delta = 0, sent_delta = 0;
	for (auto &kv : bufs_) {
		KeyBuf &kb = kv.second;
		if (kb.n == 0 && kb.sent_n == 0) {
			continue;
		}
		const int cap = kb.n == 0 ? 0 : ((kb.n + 255) / 256) * 256;
		if (kb.buf.size() != int64_t(cap) * STRIDE) {
			kb.buf.resize(int64_t(cap) * STRIDE);
		}
		if (cap > 0) {
			float *w = kb.buf.ptrw();
			size_t at = 0;
			for (int c = 0; c < n_chunks; ++c) {
				for (const Chunk::Out &o : chunks_[size_t(c)].outs) {
					if (o.key == kv.first && o.n > 0) {
						std::memcpy(w + at, o.data.data(), sizeof(float) * o.data.size());
						at += o.data.size();
					}
				}
			}
			std::memset(w + at, 0, sizeof(float) * (size_t(cap) * STRIDE - at));
			kb.bounds = AABB(kb.lo, kb.hi - kb.lo).grow(1.0);
		}
		kb.cap = cap;
		int chg = 1;
		if (cfg.skip_same) {
			uint64_t hsh = 1469598103934665603ULL;
			const uint64_t *p = reinterpret_cast<const uint64_t *>(kb.buf.ptr());
			const size_t words = size_t(kb.buf.size()) * sizeof(float) / sizeof(uint64_t);
			for (size_t i = 0; i < words; ++i) {
				hsh = (hsh ^ p[i]) * 1099511628211ULL;
				hsh ^= hsh >> 29;
			}
			if (kb.hash_ok && hsh == kb.hash && kb.sent_n == kb.n && kb.bounds_sent == kb.bounds) {
				chg = 0;
			}
			kb.hash = hsh;
			kb.hash_ok = true;
		} else {
			kb.hash_ok = false;
		}
		kb.bounds_sent = kb.bounds;
		(chg ? sent_delta : same_delta)++;
		kb.sent_n = kb.n;
		Array e;
		e.push_back(kv.first);
		e.push_back(kb.n);
		e.push_back(cap);
		e.push_back(chg);
		changed.push_back(e);
	}
	const int64_t t_end = now_us();
	const int64_t us = t_end - t_start;
	{
		std::lock_guard<std::mutex> fl(frame_stats_mx_);
		st_skip_run_ = 0;
		st_culled_ += culled_delta;
		st_evl_n_ = int64_t(n_eval);
		st_ph_prep_ += t_eval - t_start;
		st_ph_eval_ += t_join - t_eval;
		st_ph_join_ += t_end - t_join;
		st_same_ += same_delta;
		st_sent_ += sent_delta;
		st_drawn_ = drawn_n;
		st_eval_us_ += us;
		st_frames_++;
		st_frame_max_us_ = std::max(st_frame_max_us_, us);
		st_frames_over1_ += us > 1000 ? 1 : 0;
	}
	if (live_) {
		live_done();
	}
	return changed;
}

void BeltLinesDrawNative::eval_chunk(int c, double drawn, int64_t t0, int32_t per) {
	Chunk &ch = chunks_[size_t(c)];
	for (Chunk::Out &o : ch.outs) {
		o.data.clear();
		o.n = 0;
	}
	ch.frees.clear();
	ch.drawn = 0;
	const size_t lo = size_t(c) * size_t(per);
	const size_t hi = std::min(evl_use_ ? evl_.size() : recs_.size(), lo + size_t(per));
	int32_t last_kind = INT32_MIN;
	KindInfo ki;
	int32_t var_out[8];
	for (int32_t &v : var_out) {
		v = -1;
	}
	const bool no_yaw = beltn::item_max_yaw == 0.0;
	float pile_cs[MAX_PILE], pile_sn[MAX_PILE];
	for (int k = 0; k < MAX_PILE; ++k) {
		pile_cs[k] = float(std::cos(PILE_TURN * k));
		pile_sn[k] = float(std::sin(PILE_TURN * k));
	}
	for (size_t k = lo; k < hi; ++k) {
		const size_t i = evl_use_ ? size_t(evl_[k]) : k;
		ItemRec &r = recs_[i];
		if (!r.live) {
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
			ch.frees.push_back(int32_t(i));
			continue;
		}
		const Entry *e0 = skip_dead(r.hist, entry_at(r, t0));
		{
			// (a line not drawn: skipped before its place is worked out; an item crossing onto a drawn line this
			// tick is evaluated)
			const Entry *e1 = skip_dead(r.hist, entry_at(r, t0 + 1));
			const int32_t l0 = e0 && e0->blk >= 0 ? blocks_[e0->blk].line : -1;
			const int32_t l1 = e1 && e1->blk >= 0 ? blocks_[e1->blk].line : -1;
			const bool d0 = l0 >= 0 && size_t(l0) < drawn_.size() && drawn_[size_t(l0)];
			const bool d1 = l1 >= 0 && size_t(l1) < drawn_.size() && drawn_[size_t(l1)];
			if (!d0 && !d1) {
				continue;
			}
		}
		Vector3 pos;
		int32_t line = -1;
		double place;
		bool hidden;
		if (!eval_item(r, drawn, pos, line, place, hidden) || line < 0 || size_t(line) >= drawn_.size() || !drawn_[size_t(line)]) {
			continue;
		}
		if (back_hold_ || ease_on_) {
			hold_back(r, drawn, line, place, pos, hidden);
		}
		if (hidden) {
			continue;
		}
		const int32_t active_kind = (e0 && e0->blk >= 0) ? e0->kind : r.kind;
		const int32_t active_stack = (e0 && e0->blk >= 0) ? e0->stack : r.stack;
		if (active_kind != last_kind) {
			last_kind = active_kind;
			auto kit = kinds_.find(active_kind);
			ki = kit == kinds_.end() ? KindInfo() : kit->second;
			for (int32_t &v : var_out) {
				v = -1;
			}
		}
		const int64_t var = ki.variants > 1 ? beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) : 0;
		int32_t oi = var < 8 ? var_out[var] : -1;
		if (oi < 0) {
			const int64_t key = int64_t(active_kind) + var * VARIANT_STEP;
			for (size_t q = 0; q < ch.outs.size(); ++q) {
				if (ch.outs[q].key == key) {
					oi = int32_t(q);
					break;
				}
			}
			if (oi < 0) {
				oi = int32_t(ch.outs.size());
				ch.outs.emplace_back();
				ch.outs.back().key = key;
			}
			if (var < 8) {
				var_out[var] = oi;
			}
		}
		Chunk::Out &out = ch.outs[size_t(oi)];
		const int copies = std::max(1, std::min(active_stack, MAX_PILE));
		const uint32_t lh = beltn::lattice_hash(int64_t(r.uid), 17);
		const float jitter = float((lh >> 16) & 65535u) / 32767.5f - 1.0f;
		const double yaw = no_yaw ? 0.0 : beltn::yaw_for(int64_t(r.uid));
		const size_t at = out.data.size();
		out.data.resize(at + size_t(copies) * STRIDE);
		float *o = out.data.data() + at;
		for (int k = 0; k < copies; ++k, o += STRIDE) {
			float cs = pile_cs[k], sn = pile_sn[k];
			if (!no_yaw) {
				const double turn = yaw + PILE_TURN * k;
				cs = float(std::cos(turn));
				sn = float(std::sin(turn));
			}
			const float y = pos.y + ki.lift + ki.pile * float(k);
			o[0] = cs;
			o[1] = 0.0f;
			o[2] = sn;
			o[3] = pos.x;
			o[4] = 0.0f;
			o[5] = 1.0f;
			o[6] = 0.0f;
			o[7] = y;
			o[8] = -sn;
			o[9] = 0.0f;
			o[10] = cs;
			o[11] = pos.z;
			o[12] = float(var) + (k > 0 ? 128.0f : 0.0f);
			o[13] = jitter;
			o[14] = 0.0f;
			o[15] = SHOW_CLOCK;
			if (out.n == 0) {
				out.lo = out.hi = Vector3(pos.x, y, pos.z);
			} else {
				out.lo = Vector3(std::min(out.lo.x, pos.x), std::min(out.lo.y, y), std::min(out.lo.z, pos.z));
				out.hi = Vector3(std::max(out.hi.x, pos.x), std::max(out.hi.y, y), std::max(out.hi.z, pos.z));
			}
			out.n++;
		}
		ch.drawn++;
	}
}

Array BeltLinesDrawNative::frame(const PackedInt64Array &lines, double drawn) {
	if (snap_cpu_on()) {
		return frame_snap(lines, drawn);
	}
	tables_wait();
	const int64_t t_lock = now_us();
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock() && frame_skip_) {
		// (--belt-v2-frame-skip) the worker is capturing: this frame's update skipped, nothing changed
		st_frame_skips_++;
		st_skip_run_++;
		st_skip_run_max_ = std::max(st_skip_run_max_, st_skip_run_);
		return Array();
	}
	st_skip_run_ = 0;
	if (!lk.owns_lock()) {
		const bool rs = cap_resync_.load();
		frame_wants_.store(true); // (--belt-v2-capture-yield: the capture lets this frame in at its next tick)
		lk.lock(); // (the engine's worker capturing: counted, the frame's share of the 1% low)
		frame_wants_.store(false);
		const int64_t w = now_us() - t_lock;
		st_lock_waits_++;
		st_lock_wait_us_ += w;
		st_lock_wait_max_ = std::max(st_lock_wait_max_, w);
		st_resync_waits_ += rs ? 1 : 0;
	}
	Array changed;
	if (!eng_) {
		return changed;
	}
	const int64_t t_start = now_us();
	apply_pending_locked();
	refresh_geo();
	if (!view_on_) {
		view_q_valid_ = false;
	} else {
		update_view_hyst(view_, view_q_valid_, view_q_);
	}
	// (frame_lean) the culled set made again only when what it is made of changed
	uint64_t key = 1469598103934665603ull;
	auto mix = [&key](uint64_t v) { key = (key ^ v) * 1099511628211ull; };
	const bool use_idx = index_on_ && index_ok_;
	if (frame_lean_ && use_idx) {
		// (--belt-v2-frame-index) the lines' shape as the last capture's index saw it (not 18,000 lines read a frame)
		mix(struct_key_);
		mix(uint64_t(geo_gen_));
		mix(uint64_t(lines.size()));
		for (int64_t i = 0; i < lines.size(); ++i) {
			mix(uint64_t(lines[i]));
		}
		mix(view_on_ ? 1u : 0u);
		if (view_on_) {
			for (float f : view_q_) {
				uint32_t bits;
				std::memcpy(&bits, &f, 4);
				mix(bits);
			}
		}
	} else if (frame_lean_) {
		mix(uint64_t(eng_->lines.size()));
		mix(uint64_t(geo_gen_));
		for (const Line &L : eng_->lines) {
			mix(uint64_t(L.pieces.size()));
			mix(L.pieces.empty() ? 0u : uint64_t(uint32_t(L.pieces.front())));
		}
		mix(uint64_t(lines.size()));
		for (int64_t i = 0; i < lines.size(); ++i) {
			mix(uint64_t(lines[i]));
		}
		mix(view_on_ ? 1u : 0u);
		if (view_on_) {
			for (float f : view_q_) {
				uint32_t bits;
				std::memcpy(&bits, &f, 4);
				mix(bits);
			}
		}
	}
	const size_t n_lines = use_idx ? n_lines_ : eng_->lines.size();
	bool drawn_new = false;
	if (!frame_lean_ || !drawn_key_ok_ || key != drawn_key_ || drawn_.size() != n_lines) {
		drawn_new = true;
		drawn_key_ = key;
		drawn_key_ok_ = frame_lean_;
		drawn_.assign(n_lines, lines.is_empty() ? 1 : 0);
		for (int64_t i = 0; i < lines.size(); ++i) {
			if (lines[i] >= 0 && size_t(lines[i]) < drawn_.size()) {
				drawn_[size_t(lines[i])] = 1;
			}
		}
		if (view_on_) {
			// (set_view) a line is drawn when one of its pieces' geometry touches the view rect
			for (size_t li = 0; li < drawn_.size(); ++li) {
				if (!drawn_[li]) {
					continue;
				}
				bool in = false;
				const int32_t *pb = use_idx ? lp_.data() + lp_off_[li] : eng_->lines[li].pieces.data();
				const int32_t *pe = use_idx ? lp_.data() + lp_off_[li + 1] : pb + eng_->lines[li].pieces.size();
				for (const int32_t *pp = pb; pp != pe; ++pp) {
					const int32_t pi = *pp;
					if (pi < 0 || size_t(pi) >= geo_.size() || !geo_[size_t(pi)].has) {
						in = true; // (no geometry: drawn as before)
						break;
					}
					const Geo &g = geo_[size_t(pi)];
					if (g.x1 >= view_q_[0] && g.x0 <= view_q_[2] && g.z1 >= view_q_[1] && g.z0 <= view_q_[3]) {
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
	}
	const int64_t t0 = int64_t(std::floor(drawn));
	// prune what no clock from here on needs (frame_lean: once a drawn tick, the frames between have nothing new)
	if (!frame_lean_ || t0 != lean_pruned_t0_) {
		lean_pruned_t0_ = t0;
		for (size_t i = 0; i < blocks_.size(); ++i) {
			DBlock &b = blocks_[i];
			if (!b.live) {
				continue;
			}
			if (b.dead >= 0 && b.dead < t0 - 2) {
				block_set_line_index(int32_t(i), -1);
				b.live = false;
				live_blocks_count_--;
				b.kf.clear();
				retired_pending_ = true;
				retired_all_pending_ = true;
				blk_free_.push_back(int32_t(i));
				continue;
			}
			size_t drop = 0;
			while (drop + 1 < b.kf.size() && b.kf[drop + 1].t <= t0 - 1) {
				drop++;
			}
			if (drop > 0) {
				b.kf.erase(b.kf.begin(), b.kf.begin() + drop);
			}
		}
	}
	frame_t0_.store(t0);
	pruned_t0_ = t0;
	// (frame_lean: once a drawn tick, the frames between have no join it could merge; not on the capture's thread at its
	// end, as the first round-9 build did: at 100 fps that drew items standing, set-backs 0 -> 900-3,400 at station U)
	if (!mid_capture_ && (!frame_lean_ || t0 != lean_cons_t0_)) {
		lean_cons_t0_ = t0;
		const int64_t tc = now_us();
		consolidate(t0); // (not while a yielded capture is unfinished: the mirrors are part way)
		st_ph_cons_ += now_us() - tc;
		st_ph_cons_n_++;
	}
	const int64_t t_eval = now_us();
	st_ph_prep_ += t_eval - t_start;
	const int32_t per = std::max(256, chunk_);
	evl_use_ = use_idx;
	if (use_idx && (drawn_new || evl_gen_ != index_gen_)) {
		// (--belt-v2-frame-index) the drawn lines' records and the dead ones, in record order: the records the full scan
		// would draw or free (any other is skipped there before its place is worked out)
		evl_gen_ = index_gen_;
		evl_.clear();
		evm_.assign(recs_.size(), 0);
		for (size_t li = 0; li < drawn_.size() && li + 1 < lr_off_.size(); ++li) {
			if (drawn_[li]) {
				for (int32_t q = lr_off_[li]; q < lr_off_[li + 1]; ++q) {
					evm_[size_t(lr_[size_t(q)])] = 1;
				}
			}
		}
		for (int32_t i : dead_) {
			if (size_t(i) < evm_.size()) {
				evm_[size_t(i)] = 1;
			}
		}
		for (size_t i = 0; i < evm_.size(); ++i) {
			if (evm_[i]) {
				evl_.push_back(int32_t(i));
			}
		}
	}
	const size_t n_eval = use_idx ? evl_.size() : recs_.size();
	st_evl_n_ = int64_t(n_eval);
	const int n_chunks = int((n_eval + size_t(per) - 1) / size_t(per));
	if (chunks_.size() < size_t(n_chunks)) {
		chunks_.resize(size_t(n_chunks));
	}
	WorkerThreadPool *pool = threads_ ? WorkerThreadPool::get_singleton() : nullptr;
	if (pool != nullptr && n_chunks >= 2) {
		FrameGroupData d{ this, drawn, t0, per };
		WorkerThreadPool::GroupID gid = pool->add_native_group_task(&frame_group_task, &d, n_chunks, -1, true,
				String("BeltLinesDrawNative.frame"));
		pool->wait_for_group_task_completion(gid);
	} else {
		for (int c = 0; c < n_chunks; ++c) {
			eval_chunk(c, drawn, t0, per);
		}
	}
	const int64_t t_join = now_us();
	st_ph_eval_ += t_join - t_eval;
	for (auto &kv : bufs_) {
		kv.second.n = 0;
	}
	int64_t drawn_n = 0;
	for (int c = 0; c < n_chunks; ++c) {
		Chunk &ch = chunks_[size_t(c)];
		drawn_n += ch.drawn;
		for (int32_t i : ch.frees) {
			ItemRec &r = recs_[size_t(i)];
			if (r.live) {
				rec_remove_line_index(i);
				r.live = false;
				live_recs_count_--;
				by_uid_.erase(r.uid);
				rec_free_.push_back(i);
			}
		}
		for (const Chunk::Out &o : ch.outs) {
			if (o.n == 0) {
				continue;
			}
			KeyBuf &kb = bufs_[o.key];
			if (kb.n == 0) {
				kb.lo = o.lo;
				kb.hi = o.hi;
			} else {
				kb.lo = Vector3(std::min(kb.lo.x, o.lo.x), std::min(kb.lo.y, o.lo.y), std::min(kb.lo.z, o.lo.z));
				kb.hi = Vector3(std::max(kb.hi.x, o.hi.x), std::max(kb.hi.y, o.hi.y), std::max(kb.hi.z, o.hi.z));
			}
			kb.n += o.n;
		}
	}
	for (auto &kv : bufs_) {
		KeyBuf &kb = kv.second;
		if (kb.n == 0 && kb.sent_n == 0) {
			continue;
		}
		const int cap = kb.n == 0 ? 0 : ((kb.n + 255) / 256) * 256;
		if (kb.buf.size() != int64_t(cap) * STRIDE) {
			kb.buf.resize(int64_t(cap) * STRIDE);
		}
		if (cap > 0) {
			float *w = kb.buf.ptrw();
			size_t at = 0;
			for (int c = 0; c < n_chunks; ++c) {
				for (const Chunk::Out &o : chunks_[size_t(c)].outs) {
					if (o.key == kv.first && o.n > 0) {
						std::memcpy(w + at, o.data.data(), sizeof(float) * o.data.size());
						at += o.data.size();
					}
				}
			}
			std::memset(w + at, 0, sizeof(float) * (size_t(cap) * STRIDE - at));
			kb.bounds = AABB(kb.lo, kb.hi - kb.lo).grow(1.0);
		}
		kb.cap = cap;
		int chg = 1;
		if (skip_same_) {
			// (--belt-v2-skip-same) a kind whose buffer is byte for byte the last one sent needs no upload: the main thread
			// puts it with the change flag 0 as v1's steady kinds are (ItemCards.put_mv)
			uint64_t hsh = 1469598103934665603ULL;
			const uint64_t *p = reinterpret_cast<const uint64_t *>(kb.buf.ptr());
			const size_t words = size_t(kb.buf.size()) * sizeof(float) / sizeof(uint64_t);
			for (size_t i = 0; i < words; ++i) {
				hsh = (hsh ^ p[i]) * 1099511628211ULL;
				hsh ^= hsh >> 29;
			}
			if (kb.hash_ok && hsh == kb.hash && kb.sent_n == kb.n && kb.bounds_sent == kb.bounds) {
				chg = 0;
			}
			kb.hash = hsh;
			kb.hash_ok = true;
		} else {
			kb.hash_ok = false;
		}
		kb.bounds_sent = kb.bounds;
		(chg ? st_sent_ : st_same_)++;
		kb.sent_n = kb.n;
		Array e;
		e.push_back(kv.first);
		e.push_back(kb.n);
		e.push_back(cap);
		e.push_back(chg);
		changed.push_back(e);
	}
	st_drawn_ = drawn_n;
	{
		const int64_t t_end = now_us();
		st_ph_join_ += t_end - t_join;
		const int64_t us = t_end - t_start;
		st_eval_us_ += us;
		st_frames_++;
		st_frame_max_us_ = std::max(st_frame_max_us_, us);
		st_frames_over1_ += us > 1000 ? 1 : 0;
	}
	return changed;
}

void BeltLinesDrawNative::set_view(double x0, double z0, double x1, double z1) {
	if (snap_on()) {
		std::lock_guard<std::mutex> vl(view_mx_);
		view_cfg_.view_on = true;
		view_cfg_.view[0] = float(x0);
		view_cfg_.view[1] = float(z0);
		view_cfg_.view[2] = float(x1);
		view_cfg_.view[3] = float(z1);
		return;
	}
	Pend op;
	op.type = 6;
	op.x = x0;
	op.y = z0;
	op.d1 = x1;
	op.d2 = z1;
	submit(std::move(op));
}

void BeltLinesDrawNative::clear_view() {
	if (snap_on()) {
		std::lock_guard<std::mutex> vl(view_mx_);
		view_cfg_.view_on = false;
		if (gpu_job_cfg_.load(std::memory_order_acquire)) {
			view_cfg_.view_clear_gen++;
		} else {
			snap_view_q_valid_ = false;
			view_q_valid_ = false;
		}
		return;
	}
	Pend op;
	op.type = 7;
	submit(std::move(op));
}

void BeltLinesDrawNative::set_draw_square(double sx, double sz, double r) {
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.draw_sq_on = (r >= 0.0);
	view_cfg_.draw_sq[0] = float(sx);
	view_cfg_.draw_sq[1] = float(sz);
	view_cfg_.draw_sq[2] = float(r);
}

void BeltLinesDrawNative::clear_draw_square() {
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.draw_sq_on = false;
	view_cfg_.draw_sq[2] = -1.0f;
}

void BeltLinesDrawNative::set_seam_hold(bool on) {
	seam_hold_.store(on, std::memory_order_release);
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.seam_hold_on = on;
}

void BeltLinesDrawNative::set_seam_hold_state(const Vector3 &outer_sq, const PackedInt32Array &ready_chunks) {
	const int64_t n_pairs = ready_chunks.size() / 2;
	auto sorted = std::make_shared<std::vector<uint64_t>>();
	sorted->reserve(size_t(std::max<int64_t>(0, n_pairs)));
	for (int64_t i = 0; i < n_pairs; ++i) {
		const uint32_t cx = uint32_t(ready_chunks[i * 2]);
		const uint32_t cz = uint32_t(ready_chunks[i * 2 + 1]);
		sorted->push_back((uint64_t(cx) << 32) | uint64_t(cz));
	}
	std::sort(sorted->begin(), sorted->end());
	sorted->erase(std::unique(sorted->begin(), sorted->end()), sorted->end());
	const bool out_on = outer_sq.z >= 0.0f;
	std::lock_guard<std::mutex> vl(view_mx_);
	const bool sq_chg = (out_on != view_cfg_.seam_outer_sq_on) ||
			(out_on && (view_cfg_.seam_outer_sq[0] != outer_sq.x ||
					view_cfg_.seam_outer_sq[1] != outer_sq.y ||
					view_cfg_.seam_outer_sq[2] != outer_sq.z));
	const bool list_chg = !view_cfg_.seam_ready_chunks || (*view_cfg_.seam_ready_chunks != *sorted);
	if (sq_chg) {
		view_cfg_.seam_outer_sq_on = out_on;
		view_cfg_.seam_outer_sq[0] = outer_sq.x;
		view_cfg_.seam_outer_sq[1] = outer_sq.y;
		view_cfg_.seam_outer_sq[2] = outer_sq.z;
	}
	if (list_chg) {
		view_cfg_.seam_ready_chunks = std::move(sorted);
		view_cfg_.seam_ready_gen++;
	}
}

void BeltLinesDrawNative::clear_seam_hold_state() {
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.seam_outer_sq_on = false;
	view_cfg_.seam_outer_sq[2] = -1.0f;
	if (view_cfg_.seam_ready_chunks && !view_cfg_.seam_ready_chunks->empty()) {
		view_cfg_.seam_ready_chunks.reset();
		view_cfg_.seam_ready_gen++;
	}
}

void BeltLinesDrawNative::set_chunk(int n) {
	const int32_t c = std::max(256, n);
	if (snap_on()) {
		std::lock_guard<std::mutex> vl(view_mx_);
		view_cfg_.chunk = c;
		return;
	}
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	chunk_ = c;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.chunk = c;
}

void BeltLinesDrawNative::set_threads(bool on) {
	threads_ = on;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.threads = on;
}

void BeltLinesDrawNative::set_frame_lean(bool on) {
	frame_lean_ = on;
	if (!draw_snap_.load(std::memory_order_acquire)) {
		drawn_key_ok_ = false;
	}
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.frame_lean = on;
}

void BeltLinesDrawNative::set_back_hold(bool on) {
	back_hold_ = on;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.back_hold = on;
}

void BeltLinesDrawNative::set_smooth_mode(const Variant &mode) {
	int m = SMOOTH_STRICT;
	if (mode.get_type() == Variant::STRING || mode.get_type() == Variant::STRING_NAME) {
		const String s = String(mode).strip_edges().to_lower();
		if (s == "legacy" || s == "1") {
			m = SMOOTH_LEGACY;
		} else if (s == "off" || s == "0" || s == "false") {
			m = SMOOTH_OFF;
		} else {
			m = SMOOTH_STRICT;
		}
	} else {
		const int iv = int(mode);
		if (iv == SMOOTH_LEGACY) {
			m = SMOOTH_LEGACY;
		} else if (iv == SMOOTH_OFF) {
			m = SMOOTH_OFF;
		} else {
			m = SMOOTH_STRICT;
		}
	}
	smooth_mode_ = m;
	if (m == SMOOTH_LEGACY) {
		if (back_cap_ == 16.0) {
			back_cap_ = 56.0;
		}
		if (back_hold_ticks_ == 6.0) {
			back_hold_ticks_ = 60.0;
		}
	} else if (m == SMOOTH_STRICT) {
		back_cap_ = std::min(back_cap_, 16.0);
		back_hold_ticks_ = std::min(back_hold_ticks_, 6.0);
	}
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.smooth_mode = smooth_mode_;
	view_cfg_.back_cap = back_cap_;
	view_cfg_.back_hold_ticks = back_hold_ticks_;
}

String BeltLinesDrawNative::get_smooth_mode() const {
	if (smooth_mode_ == SMOOTH_LEGACY) {
		return String("legacy");
	}
	if (smooth_mode_ == SMOOTH_OFF) {
		return String("off");
	}
	return String("strict");
}

void BeltLinesDrawNative::set_pipe_depth(int depth) {
	pipe_depth_ = depth > 0 ? 1 : 0;
	pipe_depth_explicit_ = true;
}

int BeltLinesDrawNative::get_staged_queued() const {
	std::lock_guard<std::mutex> glk(gpu_staged_mx_);
	return gpu_stage_queued_;
}

void BeltLinesDrawNative::set_back_cap(double cap) {
	const double c = std::max(0.0, cap);
	back_cap_ = c;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.back_cap = c;
}

void BeltLinesDrawNative::set_back_params(double hold_ticks, double glide, double slack) {
	back_hold_ticks_ = hold_ticks;
	back_glide_ = glide;
	back_slack_ = slack;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.back_hold_ticks = hold_ticks;
	view_cfg_.back_glide = glide;
	view_cfg_.back_slack = slack;
}

void BeltLinesDrawNative::set_ease(bool on) {
	ease_on_ = on;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.ease_on = on;
}

void BeltLinesDrawNative::set_ease_params(double max_ticks, double snap) {
	ease_ticks_ = max_ticks;
	ease_snap_ = snap;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.ease_ticks = max_ticks;
	view_cfg_.ease_snap = snap;
}

void BeltLinesDrawNative::set_skip_same(bool on) {
	skip_same_ = on;
	std::lock_guard<std::mutex> vl(view_mx_);
	view_cfg_.skip_same = on;
}

PackedFloat32Array BeltLinesDrawNative::buf(int64_t key) const {
	auto it = bufs_.find(key);
	return it == bufs_.end() ? PackedFloat32Array() : it->second.buf;
}

AABB BeltLinesDrawNative::bounds(int64_t key) const {
	auto it = bufs_.find(key);
	return it == bufs_.end() ? AABB() : it->second.bounds;
}

PackedInt64Array BeltLinesDrawNative::keys() const {
	PackedInt64Array out;
	for (auto &kv : bufs_) {
		out.push_back(kv.first);
	}
	return out;
}

bool BeltLinesDrawNative::debug_push_entry(int64_t uid, int64_t tick, int32_t off_delta) {
	// (test hook) the item's newest entry again at `tick` with its offset changed: the history of an item that changes draw
	// block on every tick, written without an engine to make it (belt_lines_draw_test _hist_keep)
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	auto it = by_uid_.find(uint64_t(uid));
	if (it == by_uid_.end() || recs_[size_t(it->second)].hist.empty()) {
		return false;
	}
	ItemRec &r = recs_[size_t(it->second)];
	const Entry l = r.hist.back();
	add_entry(r, tick, l.blk, l.off + off_delta, l.kind, l.stack);
	return true;
}

bool BeltLinesDrawNative::debug_dead_entry(int64_t uid, int64_t tick_dead, int64_t tick_live) {
	// (test hook) the item's history as a restitch leaves it: an entry from tick_dead on a line the engine no longer has,
	// then its newest entry again from tick_live (belt_lines_draw_test _dead_line)
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	auto it = by_uid_.find(uint64_t(uid));
	if (it == by_uid_.end() || recs_[size_t(it->second)].hist.empty() || !eng_) {
		return false;
	}
	ItemRec &r = recs_[size_t(it->second)];
	const Entry l = r.hist.back();
	const int32_t nb = new_block(int32_t(eng_->lines.size()) + 5, tick_dead, 0);
	add_entry(r, tick_dead, nb, l.off, l.kind, l.stack);
	add_entry(r, tick_live, l.blk, l.off, l.kind, l.stack);
	return true;
}

String BeltLinesDrawNative::debug_nogeo() const {
	// (diagnostics, --belt-v2-gap-dump) the engine's pieces the drawing has no geometry for: items on them are drawn at
	// x = -place/256, z = line (point()'s fallback), which is nowhere near the belt
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	String out = String("pieces ") + itos(eng_ ? int64_t(eng_->pieces.size()) : 0) + " geo " + itos(int64_t(geo_.size())) + " nogeo:";
	if (!eng_) {
		return out;
	}
	int n = 0;
	for (size_t i = 0; i < eng_->pieces.size(); ++i) {
		if (i >= geo_.size() || !geo_[i].has) {
			const Piece &P = eng_->pieces[i];
			if (n++ < 40) {
				out += String(" [key ") + itos(P.key) + " line " + itos(P.line) + " off " + itos(P.off) + " len " + itos(P.length) + " shape " + itos(P.shape) + "]";
			}
		}
	}
	{
		std::shared_ptr<const GeoSnap> gs;
		{
			std::lock_guard<std::mutex> sl(snap_mx_);
			gs = published_geo_;
		}
		int64_t miss = 0, diff = 0;
		if (gs) {
			for (size_t i = 0; i < eng_->pieces.size(); ++i) {
				const bool live = i < geo_.size() && geo_[i].has;
				const bool snap = i < gs->geo.size() && gs->geo[i].has;
				miss += !snap ? 1 : 0;
				diff += live != snap ? 1 : 0;
			}
			out += String(" | snap geo ") + itos(int64_t(gs->geo.size())) + " no-geo " + itos(miss) + " differs-from-live " + itos(diff) + " gen " + itos(gs->geo_gen) + "/" + itos(geo_gen_) + "/" + itos(published_geo_gen_);
		} else {
			out += " | no geo snap";
		}
	}
	return out + " total " + itos(n);
}

String BeltLinesDrawNative::debug_uid(int64_t uid, double drawn) const {
	// (diagnostics, --belt-v2-gap-dump) what the tables hold for one item: its record, history and blocks
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	auto it = by_uid_.find(uint64_t(uid));
	if (it == by_uid_.end()) {
		return String("no record");
	}
	const ItemRec &r = recs_[size_t(it->second)];
	String out = String("rec ") + itos(it->second) + (r.live ? " live" : " DEAD") + " kind " + itos(r.kind) + " hist";
	for (size_t i = 0; i < r.hist.size(); ++i) {
		const Entry &e = r.hist[i];
		out += String(" [from ") + itos(e.from) + " blk " + itos(e.blk) + " off " + itos(e.off) +
				" kind " + itos(e.kind) + " stack " + itos(e.stack) + "]";
		if (e.blk >= 0 && size_t(e.blk) < blocks_.size()) {
			const DBlock &b = blocks_[size_t(e.blk)];
			out += String("{line ") + itos(b.line) + (b.live ? " live" : " dead-slot") + " born " + itos(b.born) + " dead " + itos(b.dead) + " kf";
			for (const KF &k : b.kf) {
				out += String(" (") + itos(k.t) + "," + itos(k.p) + "," + itos(k.v) + ")";
			}
			out += "}";
		}
	}
	Vector3 pos;
	int32_t line = -1;
	double place;
	bool hidden;
	const bool ok = eval_item(r, drawn, pos, line, place, hidden);
	out += String(" | eval ") + (ok ? "ok" : "FALSE") + " line " + itos(line) + " place " + String::num(place) + (hidden ? " hidden" : "");
	return out;
}

PackedFloat64Array BeltLinesDrawNative::items_at(double drawn, const PackedInt64Array &lines) const {
	tables_wait();
	if (snap_on()) {
		std::shared_ptr<const EvalSnap> snap;
		std::shared_ptr<const GeoSnap> gsnap;
		{
			std::lock_guard<std::mutex> sl(snap_mx_);
			snap = published_snap_;
			gsnap = published_geo_;
		}
		PackedFloat64Array out;
		if (!snap) {
			return out;
		}
		FrameCfg cfg;
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			cfg = view_cfg_;
		}
		std::vector<uint8_t> want(snap->lines.size(), lines.is_empty() ? 1 : 0);
		for (int64_t i = 0; i < lines.size(); ++i) {
			if (lines[i] >= 0 && size_t(lines[i]) < want.size()) {
				want[size_t(lines[i])] = 1;
			}
		}
		for (size_t li = size_t(std::max<int32_t>(snap->ghost_base(), 0)); li < want.size(); ++li) {
			want[li] = 1; // (--belt-v2-gone-ghost)
		}
		const int64_t t0_q = int64_t(std::floor(drawn));
		for (const SnapItem &it : snap->items) {
			Vector3 pos;
			int32_t line = -1;
			double place;
			bool hidden;
			if (!eval_item_snap(*snap, gsnap.get(), cfg.height, it, drawn, pos, line, place, hidden) || line < 0 ||
					size_t(line) >= want.size() || !want[size_t(line)]) {
				continue;
			}
			if ((cfg.back_hold || cfg.ease_on) && place >= 0.0 && smooth_epoch_ == snap->epoch &&
					it.rec_idx >= 0 && size_t(it.rec_idx) < smooth_.size()) {
				const SmoothState &sm = smooth_[size_t(it.rec_idx)];
				if (sm.gen == it.rec_gen && line == sm.sh_line && drawn == sm.sh_drawn && place != sm.sh_place) {
					place = sm.sh_place;
					float x, z;
					point_snap(*snap, gsnap.get(), line, place, x, z, hidden);
					pos = Vector3(x, cfg.height, z);
				}
			}
			const double v[7] = { double(int64_t(it.uid_at(t0_q))), double(line), place, pos.x, pos.y, pos.z, hidden ? 0.0 : 1.0 };
			for (double d : v) {
				out.push_back(d);
			}
		}
		return out;
	}
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock()) {
		if (capture_skip_ && async_skip_) {
			return PackedFloat64Array(); // (non-blocking read: never waits while the worker or a frame holds the tables)
		}
		lk.lock();
	}
	PackedFloat64Array out;
	if (!eng_) {
		return out;
	}
	std::vector<uint8_t> want(eng_->lines.size(), lines.is_empty() ? 1 : 0);
	for (int64_t i = 0; i < lines.size(); ++i) {
		if (lines[i] >= 0 && size_t(lines[i]) < want.size()) {
			want[size_t(lines[i])] = 1;
		}
	}
	for (const ItemRec &r : recs_) {
		if (!r.live) {
			continue;
		}
		Vector3 pos;
		int32_t line = -1;
		double place;
		bool hidden;
		if (!eval_item(r, drawn, pos, line, place, hidden) || line < 0 || size_t(line) >= want.size() || !want[size_t(line)]) {
			continue;
		}
		if ((back_hold_ || ease_on_) && place >= 0.0 && line == r.sh_line && drawn == r.sh_drawn && place != r.sh_place) {
			place = r.sh_place; // (as frame() drew it at this clock)
			float x, z;
			point(line, place, x, z, hidden);
			pos = Vector3(x, height_, z);
		}
		const double v[7] = { double(int64_t(r.uid)), double(line), place, pos.x, pos.y, pos.z, hidden ? 0.0 : 1.0 };
		for (double d : v) {
			out.push_back(d);
		}
	}
	return out;
}

Variant BeltLinesDrawNative::item_position(int64_t uid, double drawn) const {
	tables_wait();
	if (snap_on()) {
		std::shared_ptr<const EvalSnap> snap;
		std::shared_ptr<const GeoSnap> gsnap;
		{
			std::lock_guard<std::mutex> sl(snap_mx_);
			snap = published_snap_;
			gsnap = published_geo_;
		}
		if (!snap) {
			return Variant();
		}
		int32_t idx = -1;
		{
			std::lock_guard<std::mutex> pm(pos_uid_mx_);
			if (pos_uid_epoch_ != snap->epoch || pos_uid_gen_ != snap->gen) {
				pos_uid_map_.clear();
				pos_uid_map_.reserve(snap->items.size());
				for (size_t i = 0; i < snap->items.size(); ++i) {
					pos_uid_map_[snap->items[i].uid] = int32_t(i);
				}
				pos_uid_epoch_ = snap->epoch;
				pos_uid_gen_ = snap->gen;
			}
			auto it = pos_uid_map_.find(uint64_t(uid));
			if (it == pos_uid_map_.end()) {
				return Variant();
			}
			idx = it->second;
		}
		if (idx < 0 || size_t(idx) >= snap->items.size()) {
			return Variant();
		}
		FrameCfg cfg;
		{
			std::lock_guard<std::mutex> vl(view_mx_);
			cfg = view_cfg_;
		}
		const SnapItem &it = snap->items[size_t(idx)];
		Vector3 pos;
		int32_t line = -1;
		double place = 0.0;
		bool hidden = false;
		if (!eval_item_snap(*snap, gsnap.get(), cfg.height, it, drawn, pos, line, place, hidden) ||
				line < 0 || size_t(line) >= snap->lines.size()) {
			return Variant();
		}
		if ((cfg.back_hold || cfg.ease_on) && place >= 0.0 && smooth_epoch_ == snap->epoch &&
				it.rec_idx >= 0 && size_t(it.rec_idx) < smooth_.size()) {
			const SmoothState &sm = smooth_[size_t(it.rec_idx)];
			if (sm.gen == it.rec_gen && line == sm.sh_line && drawn == sm.sh_drawn && place != sm.sh_place) {
				place = sm.sh_place;
				float x, z;
				point_snap(*snap, gsnap.get(), line, place, x, z, hidden);
				pos = Vector3(x, cfg.height, z);
			}
		}
		if (hidden) {
			return Variant();
		}
		return pos;
	}
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock()) {
		if (capture_skip_ && async_skip_) {
			return Variant();
		}
		lk.lock();
	}
	if (!eng_) {
		return Variant();
	}
	auto it = by_uid_.find(uint64_t(uid));
	if (it == by_uid_.end()) {
		return Variant();
	}
	const ItemRec &r = recs_[size_t(it->second)];
	if (!r.live) {
		return Variant();
	}
	Vector3 pos;
	int32_t line = -1;
	double place = 0.0;
	bool hidden = false;
	if (!eval_item(r, drawn, pos, line, place, hidden) || line < 0 || size_t(line) >= eng_->lines.size()) {
		return Variant();
	}
	if ((back_hold_ || ease_on_) && place >= 0.0 && line == r.sh_line && drawn == r.sh_drawn && place != r.sh_place) {
		place = r.sh_place;
		float x, z;
		point(line, place, x, z, hidden);
		pos = Vector3(x, height_, z);
	}
	if (hidden) {
		return Variant();
	}
	return pos;
}

Array BeltLinesDrawNative::truth_points_from_bufs(const PackedFloat32Array &rects) const {
	Array out;
	const int64_t nr = rects.size() / 4;
	for (auto &kv : bufs_) {
		const KeyBuf &kb = kv.second;
		if (kb.n == 0) {
			continue;
		}
		PackedInt32Array pts;
		const float *b = kb.buf.ptr();
		for (int i = 0; i < kb.n; ++i) {
			const float *o = b + size_t(i) * STRIDE;
			if (o[12] >= 127.5f) {
				continue;
			}
			const float x = o[3], z = o[11];
			bool in = nr == 0;
			for (int64_t r = 0; r < nr && !in; ++r) {
				in = x >= rects[r * 4] && z >= rects[r * 4 + 1] && x <= rects[r * 4 + 2] && z <= rects[r * 4 + 3];
			}
			if (in) {
				pts.push_back(int32_t(std::lround(x * 256.0f)));
				pts.push_back(int32_t(std::lround(z * 256.0f)));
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

Array BeltLinesDrawNative::truth_points(const PackedFloat32Array &rects) const {
	if (snap_cpu_on()) {
		// Lock-free: bufs_ is exclusively frame-owned (caller joined any pool frame before calling truth_points()).
		Array out = truth_points_from_bufs(rects);
		last_truth_ = out;
		return out;
	}
	if (snap_gpu_on()) {
		if (gpu_presented_truth_.load(std::memory_order_acquire)) {
			bool pipe_applied = false;
			bool tbl_valid = false;
			bool shadow_valid = false;
			double req_tick = -1.0;
			float height = 0.0f;
			uint64_t presented_live_seq = 0;
			std::shared_ptr<const EvalSnap> p_snap;
			std::shared_ptr<const GeoSnap> p_gsnap;
			std::vector<uint8_t> p_mask;
			{
				std::lock_guard<std::mutex> plk(gpu_presented_mx_);
				pipe_applied = gpu_pipe_applied_;
				req_tick = gpu_presented_meta_.req_tick;
				height = gpu_presented_meta_.height;
				presented_live_seq = gpu_presented_meta_.live_seq;
				if (pipe_applied) {
					gpu_presented_truth_armed_.store(true, std::memory_order_release);
					shadow_valid = gpu_shadow_.valid && req_tick >= 0.0;
					tbl_valid = !shadow_valid && gpu_presented_tbl_.valid && req_tick >= 0.0;
					if (!shadow_valid && !tbl_valid && gpu_presented_snap_ && req_tick >= 0.0) {
						p_snap = gpu_presented_snap_;
						p_gsnap = gpu_presented_gsnap_;
						p_mask = gpu_presented_drawn_mask_;
					}
				}
			}
			if (pipe_applied) {
				if (shadow_valid) {
					Array out = gpu_truth_points_from_shadow_locked(rects);
					last_truth_ = out;
					return out;
				}
				if (tbl_valid) {
					std::lock_guard<std::mutex> plk(gpu_presented_mx_);
					if (gpu_presented_tbl_.valid && gpu_presented_meta_.req_tick >= 0.0) {
						Array out = gpu_truth_points_from_tbl(gpu_presented_tbl_, gpu_presented_meta_.req_tick, rects);
						last_truth_ = out;
						return out;
					}
				}
				if (presented_live_seq > 0 && gpu_live_seq_.load(std::memory_order_acquire) == presented_live_seq) {
					std::unique_lock<std::mutex> glk(gpu_frame_mx_, std::try_to_lock);
					if (glk.owns_lock() && gpu_live_seq_.load(std::memory_order_acquire) == presented_live_seq) {
						Array out = gpu_truth_points_locked(rects);
						last_truth_ = out;
						return out;
					}
				}
				if (p_snap) {
					Array out = gpu_truth_points_from_presented_snap(*p_snap, p_gsnap.get(), p_mask, req_tick, height, rects);
					last_truth_ = out;
					return out;
				}
				return last_truth_;
			}
			std::lock_guard<std::mutex> glk(gpu_frame_mx_);
			Array out = gpu_truth_points_locked(rects);
			last_truth_ = out;
			return out;
		}
		bool use_shadow = false;
		{
			std::lock_guard<std::mutex> plk(gpu_presented_mx_);
			use_shadow = gpu_pipe_applied_ && gpu_shadow_.valid && gpu_presented_meta_.req_tick >= 0.0;
		}
		if (use_shadow) {
			Array out = gpu_truth_points_from_shadow_locked(rects);
			last_truth_ = out;
			return out;
		}
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		Array out = gpu_truth_points_locked(rects);
		last_truth_ = out;
		return out;
	}
	tables_wait();
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock()) {
		if (frame_skip_) {
			if (is_gpu_mode()) {
				st_gpu_truth_skips_.fetch_add(1, std::memory_order_relaxed);
			}
			return last_truth_; // (the frame skipped too: its buffers are the last frame's)
		}
		lk.lock();
	}
	if (is_gpu_mode()) {
		std::lock_guard<std::mutex> glk(gpu_frame_mx_);
		Array out = gpu_truth_points_locked(rects);
		last_truth_ = out;
		return out;
	}
	Array out = truth_points_from_bufs(rects);
	last_truth_ = out;
	return out;
}

Dictionary BeltLinesDrawNative::gpu_tables(double drawn) const {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	Dictionary d;
	if (!eng_) {
		return d;
	}
	const int64_t t0 = int64_t(std::floor(drawn));
	const int64_t base = t0 - 64;
	d["base"] = base;
	// blocks: 4 + GPU_KF * 3 floats a block id: [line, keyframes, 0, 0, (t - base, p, v) ...] the last GPU_KF
	PackedFloat32Array bl;
	bl.resize(int64_t(blocks_.size()) * (4 + GPU_KF * 3));
	float *bw = bl.ptrw();
	for (size_t i = 0; i < blocks_.size(); ++i) {
		const DBlock &b = blocks_[i];
		float *o = bw + i * (4 + GPU_KF * 3);
		std::memset(o, 0, sizeof(float) * (4 + GPU_KF * 3));
		if (!b.live) {
			o[0] = -1.0f;
			continue;
		}
		const size_t n = std::min<size_t>(b.kf.size(), GPU_KF);
		const size_t s = b.kf.size() - n;
		o[0] = float(b.line);
		o[1] = float(n);
		for (size_t k = 0; k < n; ++k) {
			o[4 + k * 3] = float(b.kf[s + k].t - base);
			o[5 + k * 3] = float(b.kf[s + k].p);
			o[6 + k * 3] = float(b.kf[s + k].v);
		}
	}
	d["blocks"] = bl;
	// lines: [first piece row, pieces, length, 0]; pieces (front first): [off, length, first point, points | hidden 1024]
	PackedFloat32Array ln, pc, pt;
	int32_t prow = 0, ptrow = 0;
	for (const Line &L : eng_->lines) {
		const float v[4] = { float(prow), float(L.pieces.size()), float(L.length), 0.0f };
		for (float f : v) {
			ln.push_back(f);
		}
		for (int32_t pi : L.pieces) {
			const Piece &P = eng_->pieces[pi];
			const Geo *g = size_t(pi) < geo_.size() && geo_[pi].has ? &geo_[pi] : nullptr;
			const int n = g ? g->n : 0;
			const float w[4] = { float(P.off), float(P.length), float(ptrow), float(n + (g && g->hidden ? 1024 : 0)) };
			for (float f : w) {
				pc.push_back(f);
			}
			for (int k = 0; k < n; ++k) {
				pt.push_back(g->x[k]);
				pt.push_back(height_);
				pt.push_back(g->z[k]);
				pt.push_back(1.0f);
			}
			ptrow += n;
			prow++;
		}
	}
	d["lines"] = ln;
	d["pieces"] = pc;
	d["points"] = pt;
	// items, per kind key: 8 floats an instance [blk before, off before, blk, off, from - base, copy, uid low 20 bits, 0]
	Dictionary items;
	for (const ItemRec &r : recs_) {
		if (!r.live || r.hist.empty()) {
			continue;
		}
		const Entry *e0 = entry_at(r, t0);
		if (!e0 || e0->blk < 0) {
			continue;
		}
		const Entry &last = r.hist.back();
		const Entry *prev = r.hist.size() > 1 ? &r.hist[r.hist.size() - 2] : &last;
		const int32_t active_kind = e0->kind;
		const int32_t active_stack = e0->stack;
		auto kit = kinds_.find(active_kind);
		const KindInfo ki = kit == kinds_.end() ? KindInfo() : kit->second;
		const int64_t key = int64_t(active_kind) + beltn::lattice_variant(int64_t(r.uid), 0, ki.variants) * VARIANT_STEP;
		PackedFloat32Array a = items.get(key, PackedFloat32Array());
		const int copies = std::max(1, std::min(active_stack, MAX_PILE));
		for (int c = 0; c < copies; ++c) {
			const float v[8] = { float(prev->blk), float(prev->off), float(last.blk), float(last.off), float(last.from - base),
				float(c), float(int64_t(r.uid) & 0xFFFFF), 0.0f };
			for (float f : v) {
				a.push_back(f);
			}
		}
		items[key] = a;
	}
	d["items"] = items;
	return d;
}

Dictionary BeltLinesDrawNative::stats() const {
	tables_wait();
	std::unique_lock<std::mutex> lk(tables_mx_, std::try_to_lock);
	if (!lk.owns_lock() && (defer_setters_ || stats_fast_)) {
		return Dictionary(); // (--belt-v2-defer-setters / --belt-v2-stats-fast: never wait for the tables)
	}
	if (!lk.owns_lock()) {
		lk.lock();
	}
	Dictionary d;
	int64_t live_r = 0, live_b = 0;
	if (stats_fast_) {
		live_r = live_recs_count_;
		live_b = live_blocks_count_;
	} else {
		for (const ItemRec &r : recs_) {
			live_r += r.live ? 1 : 0;
		}
		for (const DBlock &b : blocks_) {
			live_b += b.live ? 1 : 0;
		}
	}
	d["records_written"] = st_records_;
	d["keyframes_written"] = st_kf_;
	d["blocks_made"] = st_blocks_;
	d["slow_paths"] = st_slow_;
	d["quick_paths"] = st_cheap_;
	d["resyncs"] = st_resync_;
	d["rewinds_seen"] = st_rewinds_;
	d["lost_history"] = st_lost_;
	d["captures_on_worker"] = st_worker_caps_;
	d["capture_skipped"] = st_skipped_;
	d["us_sweep"] = st_sweep_us_;
	d["us_quick"] = st_quick_us_;
	d["us_quickfail"] = st_quickfail_us_;
	d["us_slow"] = st_slow_us_;
	d["us_end"] = st_end_us_;
	d["capture_us"] = st_capture_us_;
	{
		std::lock_guard<std::mutex> fl(frame_stats_mx_);
		d["eval_us"] = st_eval_us_;
		d["phase_prep_us"] = st_ph_prep_;
		d["phase_eval_us"] = st_ph_eval_;
		d["phase_join_us"] = st_ph_join_;
		d["frames"] = st_frames_;
		d["frame_max_us"] = st_frame_max_us_;
		d["frames_over_1ms"] = st_frames_over1_;
		d["lock_waits"] = st_lock_waits_;
		d["lock_wait_us"] = st_lock_wait_us_;
		d["lock_wait_max_us"] = st_lock_wait_max_;
		d["frame_skips"] = st_frame_skips_;
		d["eval_records"] = st_evl_n_;
		d["frame_skip_run_max"] = st_skip_run_max_;
		d["kinds_same"] = st_same_;
		d["kinds_sent"] = st_sent_;
		d["lock_waits_resync"] = st_resync_waits_;
		d["items_drawn"] = st_drawn_;
		d["lines_culled"] = st_culled_;
		d["gpu_items_pages_dirty"] = st_gpu_items_pages_dirty_;
		d["gpu_blocks_pages_dirty"] = st_gpu_blocks_pages_dirty_;
		d["gpu_items_pages"] = st_gpu_items_pages_;
		d["gpu_items_rows"] = st_gpu_items_rows_;
		d["gpu_items_top"] = st_gpu_items_top_;
		d["gpu_blocks_pages"] = st_gpu_blocks_pages_;
		d["gpu_blocks_rows"] = st_gpu_blocks_rows_;
		d["gpu_blk_top"] = st_gpu_blk_top_;
		d["gpu_blk_free"] = st_gpu_blk_free_;
		d["gpu_relayouts"] = st_gpu_relayouts_;
		d["gpu_max_layers"] = gpu_max_layers_;
		d["gpu_items_free_slots"] = st_gpu_items_free_slots_;
		d["gpu_active_smooth_blks"] = st_gpu_active_smooth_blks_;
		d["gpu_active_smooth_recs"] = st_gpu_active_smooth_recs_;
		d["gpu_mv_kind_scans"] = st_gpu_mv_kind_scans_;
		d["gpu_mv_slot_evals"] = st_gpu_mv_slot_evals_;
		d["gpu_upload_refused"] = st_gpu_upload_refused_.load(std::memory_order_relaxed);
		d["gpu_requeues"] = st_gpu_requeues_;
		d["gpu_audit_runs"] = st_gpu_audit_runs_;
		d["gpu_audit_mismatches"] = st_gpu_audit_mismatches_;
	}
	d["phase_consolidate_us"] = st_ph_cons_;
	d["phase_consolidate_n"] = st_ph_cons_n_;
	d["back_held"] = st_back_held_.load();
	d["eased"] = st_eased_.load();
	d["ease_snaps"] = st_ease_snaps_.load();
	d["relabels"] = st_relabels_;
	d["sweep_dup"] = st_sweep_dup_;
	d["hist_merged"] = st_hist_merged_;
	d["capture_yields"] = st_yields_;
	d["index_builds"] = st_index_n_;
	d["index_us"] = st_index_us_;
	d["draw_snap"] = draw_snap_.load(std::memory_order_acquire);
	d["gpu_snap_on"] = snap_gpu_on();
	d["gpu_smooth_exact"] = gpu_smooth_exact_.load(std::memory_order_acquire);
	d["smooth_mode"] = get_smooth_mode();
	d["pipe_depth"] = pipe_depth_;
	d["snap_force_full"] = st_snap_force_full_;
	d["last_force_full"] = gpu_last_force_full_;
	d["attach_pending"] = pend_attach_has_.load(std::memory_order_acquire);
	d["gpu_truth_skips"] = st_gpu_truth_skips_.load(std::memory_order_relaxed);
	d["snap_publishes"] = st_snap_publishes_.load(std::memory_order_relaxed);
	d["snap_us"] = st_snap_us_.load(std::memory_order_relaxed);
	d["setters_deferred"] = st_deferred_.load(std::memory_order_relaxed);
	d["capture_yields_resync"] = st_yields_resync_;
	d["last_resync_from"] = st_resync_from_;
	d["resyncs_partial"] = st_resync_part_;
	d["resync_lines"] = st_resync_lines_;
	d["rewinds_unchanged"] = st_resync_none_;
	d["resync_zombies"] = int64_t(st_resync_zombies_);
	d["relabel_undone"] = st_relabel_undone_;
	d["patch_rehomes"] = st_rehome_;
	d["patch_rehome_items"] = st_rehome_items_;
	d["patch_rehome_ghosts"] = st_rehome_ghosts_;
	d["patch_rehome_gone"] = st_rehome_gone_;
	d["patch_rehome_skips"] = st_rehome_skip_;
	d["patch_ghost_lines"] = st_ghost_lines_;
	d["patch_ghost_blocks"] = st_ghost_blocks_;
	d["patch_turned_lines"] = st_turn_pieces_;
	{
		int64_t gl = 0;
		for (const GhostLine &G : ghosts_) {
			gl += G.live ? 1 : 0;
		}
		d["ghost_lines_live"] = gl;
	}
	d["live_items"] = live_r;
	d["live_blocks"] = live_b;
	d["ticks_read"] = st_ticks_;
	PackedInt64Array why;
	for (int64_t w : st_why_) {
		why.push_back(w);
	}
	d["quick_fail"] = why;
	return d;
}

void BeltLinesDrawNative::debug_hold_tables(int ms) {
	debug_hold_wait();
	std::atomic<bool> held{ false };
	hold_thr_ = std::thread([this, ms, &held]() {
		std::lock_guard<std::mutex> lk(tables_mx_);
		held.store(true);
		std::this_thread::sleep_for(std::chrono::milliseconds(ms));
	});
	while (!held.load()) {
		std::this_thread::yield();
	}
}

BeltLinesDrawNative::~BeltLinesDrawNative() {
	gpu_worker_stop();
	if (cap_owner_ != 0) {
		BeltLinesNative *e = Object::cast_to<BeltLinesNative>(ObjectDB::get_instance(cap_owner_));
		if (e) {
			e->detach_capture(uint64_t(get_instance_id()));
		}
	}
	debug_hold_wait();
}

void BeltLinesDrawNative::debug_hold_wait() {
	if (hold_thr_.joinable()) {
		hold_thr_.join();
	}
}

void BeltLinesDrawNative::reset_stats() {
	std::lock_guard<std::mutex> lk(tables_mx_);
	st_records_ = st_kf_ = st_blocks_ = st_slow_ = st_cheap_ = st_resync_ = st_rewinds_ = st_lost_ = st_worker_caps_ = st_skipped_ = 0;
	st_capture_us_ = st_ticks_ = 0;
	st_index_n_ = st_index_us_ = 0;
	st_ph_cons_ = st_ph_cons_n_ = 0;
	st_snap_publishes_.store(0, std::memory_order_relaxed);
	st_snap_us_.store(0, std::memory_order_relaxed);
	st_back_held_.store(0);
	st_eased_.store(0);
	st_ease_snaps_.store(0);
	st_deferred_.store(0, std::memory_order_relaxed);
	st_relabels_ = 0;
	st_sweep_dup_ = 0;
	st_hist_merged_ = 0;
	st_yields_ = st_yields_resync_ = 0;
	st_resync_part_ = st_resync_lines_ = st_resync_none_ = 0;
	st_resync_zombies_ = 0;
	st_relabel_undone_ = 0;
	st_rehome_ = st_rehome_items_ = st_rehome_ghosts_ = st_rehome_gone_ = st_rehome_skip_ = 0;
	st_gpu_truth_skips_.store(0, std::memory_order_relaxed);
	for (int64_t &w : st_why_) {
		w = 0;
	}
	std::lock_guard<std::mutex> fl(frame_stats_mx_);
	st_eval_us_ = st_drawn_ = 0;
	st_gpu_items_pages_dirty_ = 0;
	st_gpu_blocks_pages_dirty_ = 0;
	st_gpu_active_smooth_blks_ = 0;
	st_gpu_active_smooth_recs_ = 0;
	st_gpu_mv_kind_scans_ = 0;
	st_gpu_mv_slot_evals_ = 0;
	st_frame_skips_ = st_skip_run_ = st_skip_run_max_ = 0;
	st_ph_prep_ = st_ph_eval_ = st_ph_join_ = 0;
	st_frames_ = st_frame_max_us_ = st_frames_over1_ = st_lock_waits_ = st_lock_wait_us_ = st_lock_wait_max_ = 0;
	st_resync_waits_ = 0;
	st_culled_ = st_same_ = st_sent_ = st_evl_n_ = 0;
}

PackedInt64Array BeltLinesDrawNative::block_of(int64_t uid) const {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	PackedInt64Array out;
	auto it = by_uid_.find(uint64_t(uid));
	if (it == by_uid_.end() || recs_[it->second].hist.empty()) {
		return out;
	}
	const int32_t b = recs_[it->second].hist.back().blk;
	if (b < 0) {
		return out;
	}
	out.push_back(b);
	for (const KF &k : blocks_[b].kf) {
		out.push_back(k.t);
		out.push_back(k.p);
		out.push_back(k.v);
	}
	return out;
}

// (diagnostics) an item's history: [from, block, offset, born, dead, [t, p, v, ...]] an entry
Array BeltLinesDrawNative::item_debug(int64_t uid) const {
	tables_wait();
	std::lock_guard<std::mutex> lk(tables_mx_);
	Array out;
	auto it = by_uid_.find(uint64_t(uid));
	if (it == by_uid_.end()) {
		return out;
	}
	const ItemRec &r = recs_[it->second];
	for (size_t i = 0; i < r.hist.size(); ++i) {
		const Entry &e = r.hist[i];
		Array row;
		row.push_back(e.from);
		row.push_back(e.blk);
		row.push_back(e.off);
		PackedInt64Array kfs;
		if (e.blk >= 0 && size_t(e.blk) < blocks_.size()) {
			const DBlock &b = blocks_[size_t(e.blk)];
			row.push_back(b.born);
			row.push_back(b.dead);
			for (const KF &k : b.kf) {
				kfs.push_back(k.t);
				kfs.push_back(k.p);
				kfs.push_back(k.v);
			}
		}
		row.push_back(kfs);
		out.push_back(row);
	}
	return out;
}

void BeltLinesDrawNative::clear_cpu_post(Object *cards_obj) {
	if (cards_obj != nullptr && !cpu_shown_.empty()) {
		const PackedFloat32Array empty_buf;
		const AABB empty_box;
		for (const auto &kv : cpu_shown_) {
			cards_obj->call(sn_put_mv_, kv.first, empty_buf, 0, 0, empty_box);
		}
	}
	cpu_shown_.clear();
}

void BeltLinesDrawNative::reset_cpu_post(bool rebuild_kinds) {
	cpu_kinds_sent_.clear();
	gpu_up_kinds_sent_.clear();
	if (rebuild_kinds) {
		cpu_shown_.clear();
		cpu_aabb_sent_.clear();
	}
}

bool BeltLinesDrawNative::sync_kind_info(int64_t base_id, Object *cards_obj) {
	return ensure_kind_info(cards_obj, gpu_up_kinds_sent_, base_id);
}

Array BeltLinesDrawNative::post_frame_cpu(const Array &changed, Object *cards_obj, bool aabb_hold, bool skip_same,
		int upload_every, int post_budget_us) {
	cpu_upload_frame_++;
	Array out;
	if (cards_obj == nullptr) {
		out.push_back(int64_t(0));
		out.push_back(int64_t(0));
		out.push_back(int64_t(0));
		out.push_back(int64_t(0));
		out.push_back(AABB());
		return out;
	}
	const int64_t cur_epoch = int64_t(cards_obj->get(sn_epoch_));
	if (cur_epoch != cpu_cards_epoch_) {
		cpu_cards_epoch_ = cur_epoch;
		cpu_kinds_sent_.clear();
	}
	const bool skip_list = (upload_every > 1 && (cpu_upload_frame_ % upload_every) != 0);
	AABB any;
	bool first = true;
	const int64_t tp0 = now_us();
	int64_t t_kind = 0;
	int64_t t_put = 0;
	int64_t deferred = 0;
	if (!skip_list) {
		for (int64_t i = 0; i < changed.size(); ++i) {
			Array c = changed[i];
			if (c.size() < 3) {
				continue;
			}
			const int64_t key = int64_t(c[0]);
			const int n = int(c[1]);
			const int cap = int(c[2]);
			if (post_budget_us > 0 && n > 0 && cpu_shown_.find(key) == cpu_shown_.end() && (now_us() - tp0) > int64_t(post_budget_us)) {
				deferred++;
				continue;
			}
			const int64_t tk = now_us();
			ensure_kind_info(cards_obj, cpu_kinds_sent_, item_of_key(key));
			t_kind += now_us() - tk;

			auto bit = bufs_.find(key);
			const PackedFloat32Array buf = (bit == bufs_.end()) ? PackedFloat32Array() : bit->second.buf;
			const AABB b = (bit == bufs_.end()) ? AABB() : bit->second.bounds;
			AABB sent = b;
			if (aabb_hold && n > 0) {
				auto ait = cpu_aabb_sent_.find(key);
				if (ait != cpu_aabb_sent_.end() && ait->second.encloses(b) &&
						ait->second.size.length_squared() < 16.0f * b.size.length_squared() + 4096.0f) {
					sent = ait->second;
				} else {
					sent = b.grow(16.0f);
					cpu_aabb_sent_[key] = sent;
				}
			}
			const int chg_val = (skip_same && c.size() > 3) ? int(c[3]) : -1;
			const int64_t tq = now_us();
			cards_obj->call(sn_put_mv_, key, buf, n, cap, sent, false, chg_val);
			t_put += now_us() - tq;
			if (n > 0) {
				cpu_shown_[key] = n;
				any = first ? b : any.merge(b);
				first = false;
			} else {
				cpu_shown_.erase(key);
			}
		}
	}
	out.push_back(t_kind);
	out.push_back(t_put);
	out.push_back(deferred);
	out.push_back(first ? int64_t(0) : int64_t(1));
	out.push_back(any);
	return out;
}

void BeltLinesDrawNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("attach", "engine"), &BeltLinesDrawNative::attach);
	ClassDB::bind_method(D_METHOD("clear"), &BeltLinesDrawNative::clear);
	ClassDB::bind_method(D_METHOD("set_pieces", "meta"), &BeltLinesDrawNative::set_pieces);
	ClassDB::bind_method(D_METHOD("update_pieces", "meta"), &BeltLinesDrawNative::update_pieces);
	ClassDB::bind_method(D_METHOD("sync_geo"), &BeltLinesDrawNative::sync_geo);
	ClassDB::bind_method(D_METHOD("set_height", "h"), &BeltLinesDrawNative::set_height);
	ClassDB::bind_method(D_METHOD("set_curve_blend", "b"), &BeltLinesDrawNative::set_curve_blend);
	ClassDB::bind_method(D_METHOD("set_kind", "kind", "variants", "lift", "pile"), &BeltLinesDrawNative::set_kind);
	ClassDB::bind_method(D_METHOD("set_kind_full", "kind", "variants", "lift", "pile", "turns"), &BeltLinesDrawNative::set_kind_full);
	ClassDB::bind_method(D_METHOD("set_gpu_mode", "on"), &BeltLinesDrawNative::set_gpu_mode);
	ClassDB::bind_method(D_METHOD("set_gpu_vars_all", "on"), &BeltLinesDrawNative::set_gpu_vars_all);
	ClassDB::bind_method(D_METHOD("get_gpu_vars_all"), &BeltLinesDrawNative::get_gpu_vars_all);
	ClassDB::bind_method(D_METHOD("set_gpu_tight_bounds", "on"), &BeltLinesDrawNative::set_gpu_tight_bounds);
	ClassDB::bind_method(D_METHOD("get_gpu_tight_bounds"), &BeltLinesDrawNative::get_gpu_tight_bounds);
	ClassDB::bind_method(D_METHOD("set_gpu_compact_tight", "on"), &BeltLinesDrawNative::set_gpu_compact_tight);
	ClassDB::bind_method(D_METHOD("get_gpu_compact_tight"), &BeltLinesDrawNative::get_gpu_compact_tight);
	ClassDB::bind_method(D_METHOD("set_lod_bands", "split", "anchor", "d1", "d2", "jit"), &BeltLinesDrawNative::set_lod_bands);
	ClassDB::bind_method(D_METHOD("set_band_hyst", "hyst"), &BeltLinesDrawNative::set_band_hyst);
	ClassDB::bind_method(D_METHOD("get_band_hyst"), &BeltLinesDrawNative::get_band_hyst);
	ClassDB::bind_method(D_METHOD("set_band_ready_guard", "on"), &BeltLinesDrawNative::set_band_ready_guard);
	ClassDB::bind_method(D_METHOD("get_band_ready_guard"), &BeltLinesDrawNative::get_band_ready_guard);
	ClassDB::bind_method(D_METHOD("set_band_readiness_active", "on"), &BeltLinesDrawNative::set_band_readiness_active);
	ClassDB::bind_method(D_METHOD("set_band_key_ready", "key", "ready"), &BeltLinesDrawNative::set_band_key_ready);
	ClassDB::bind_method(D_METHOD("clear_band_ready_keys"), &BeltLinesDrawNative::clear_band_ready_keys);
	ClassDB::bind_method(D_METHOD("gpu_frame", "lines", "drawn", "mv_on", "mv_max_band"), &BeltLinesDrawNative::gpu_frame);
	ClassDB::bind_method(D_METHOD("gpu_stage_frame", "lines", "drawn", "mv_on", "mv_max_band"), &BeltLinesDrawNative::gpu_stage_frame);
	ClassDB::bind_method(D_METHOD("gpu_apply_staged", "cards", "want_mv", "mv_band", "gh_lo", "gh_hi"), &BeltLinesDrawNative::gpu_apply_staged);
	ClassDB::bind_method(D_METHOD("gpu_clear_staged"), &BeltLinesDrawNative::gpu_clear_staged);
	ClassDB::bind_method(D_METHOD("gpu_upload_reset", "cards", "clear_shader_params"), &BeltLinesDrawNative::gpu_upload_reset);
	ClassDB::bind_method(D_METHOD("set_gpu_max_layers", "n"), &BeltLinesDrawNative::set_gpu_max_layers);
	ClassDB::bind_method(D_METHOD("sync_kind_info", "base_id", "cards"), &BeltLinesDrawNative::sync_kind_info);
	ClassDB::bind_method(D_METHOD("post_frame_cpu", "changed", "cards", "aabb_hold", "skip_same", "upload_every", "post_budget_us"), &BeltLinesDrawNative::post_frame_cpu);
	ClassDB::bind_method(D_METHOD("clear_cpu_post", "cards"), &BeltLinesDrawNative::clear_cpu_post);
	ClassDB::bind_method(D_METHOD("reset_cpu_post", "rebuild_kinds"), &BeltLinesDrawNative::reset_cpu_post);
	ClassDB::bind_method(D_METHOD("gpu_mv_buf", "key"), &BeltLinesDrawNative::gpu_mv_buf);
	ClassDB::bind_method(D_METHOD("gpu_mv_prev_buf", "key"), &BeltLinesDrawNative::gpu_mv_prev_buf);
	ClassDB::bind_method(D_METHOD("gpu_eval_items_at", "drawn", "lines"), &BeltLinesDrawNative::gpu_eval_items_at);
	ClassDB::bind_method(D_METHOD("gpu_slot_uids"), &BeltLinesDrawNative::gpu_slot_uids);
	ClassDB::bind_method(D_METHOD("capture"), &BeltLinesDrawNative::capture);
	ClassDB::bind_method(D_METHOD("needs_capture"), &BeltLinesDrawNative::needs_capture);
	ClassDB::bind_method(D_METHOD("set_fast_capture", "on"), &BeltLinesDrawNative::set_fast_capture);
	ClassDB::bind_method(D_METHOD("set_async_skip", "on"), &BeltLinesDrawNative::set_async_skip);
	ClassDB::bind_method(D_METHOD("set_capture_skip", "on"), &BeltLinesDrawNative::set_capture_skip);
	ClassDB::bind_method(D_METHOD("set_frame_skip", "on"), &BeltLinesDrawNative::set_frame_skip);
	ClassDB::bind_method(D_METHOD("set_draw_snap", "on"), &BeltLinesDrawNative::set_draw_snap);
	ClassDB::bind_method(D_METHOD("get_draw_snap"), &BeltLinesDrawNative::get_draw_snap);
	ClassDB::bind_method(D_METHOD("set_gpu_snap", "on"), &BeltLinesDrawNative::set_gpu_snap);
	ClassDB::bind_method(D_METHOD("get_gpu_snap"), &BeltLinesDrawNative::get_gpu_snap);
	ClassDB::bind_method(D_METHOD("set_gpu_smooth_exact", "on"), &BeltLinesDrawNative::set_gpu_smooth_exact);
	ClassDB::bind_method(D_METHOD("get_gpu_smooth_exact"), &BeltLinesDrawNative::get_gpu_smooth_exact);
	ClassDB::bind_method(D_METHOD("set_defer_setters", "on"), &BeltLinesDrawNative::set_defer_setters);
	ClassDB::bind_method(D_METHOD("set_meta_relay", "on"), &BeltLinesDrawNative::set_meta_relay);
	ClassDB::bind_method(D_METHOD("get_meta_relay"), &BeltLinesDrawNative::get_meta_relay);
	ClassDB::bind_method(D_METHOD("get_defer_setters"), &BeltLinesDrawNative::get_defer_setters);
	ClassDB::bind_method(D_METHOD("set_stats_fast", "on"), &BeltLinesDrawNative::set_stats_fast);
	ClassDB::bind_method(D_METHOD("get_stats_fast"), &BeltLinesDrawNative::get_stats_fast);
	ClassDB::bind_method(D_METHOD("set_skip_same", "on"), &BeltLinesDrawNative::set_skip_same);
	ClassDB::bind_method(D_METHOD("set_frame_index", "on"), &BeltLinesDrawNative::set_frame_index);
	ClassDB::bind_method(D_METHOD("debug_hold_tables", "ms"), &BeltLinesDrawNative::debug_hold_tables);
	ClassDB::bind_method(D_METHOD("debug_hold_wait"), &BeltLinesDrawNative::debug_hold_wait);
	ClassDB::bind_method(D_METHOD("captured_tick"), &BeltLinesDrawNative::captured_tick);
	ClassDB::bind_method(D_METHOD("tables_from"), &BeltLinesDrawNative::tables_from);
	ClassDB::bind_method(D_METHOD("frame", "lines", "drawn"), &BeltLinesDrawNative::frame);
	ClassDB::bind_method(D_METHOD("buf", "key"), &BeltLinesDrawNative::buf);
	ClassDB::bind_method(D_METHOD("bounds", "key"), &BeltLinesDrawNative::bounds);
	ClassDB::bind_method(D_METHOD("keys"), &BeltLinesDrawNative::keys);
	ClassDB::bind_method(D_METHOD("items_at", "drawn", "lines"), &BeltLinesDrawNative::items_at);
	ClassDB::bind_method(D_METHOD("item_position", "uid", "drawn"), &BeltLinesDrawNative::item_position);
	ClassDB::bind_method(D_METHOD("debug_uid", "uid", "drawn"), &BeltLinesDrawNative::debug_uid);
	ClassDB::bind_method(D_METHOD("debug_nogeo"), &BeltLinesDrawNative::debug_nogeo);
	ClassDB::bind_method(D_METHOD("debug_dead_entry", "uid", "tick_dead", "tick_live"), &BeltLinesDrawNative::debug_dead_entry);
	ClassDB::bind_method(D_METHOD("debug_push_entry", "uid", "tick", "off_delta"), &BeltLinesDrawNative::debug_push_entry);
	ClassDB::bind_method(D_METHOD("truth_points", "rects"), &BeltLinesDrawNative::truth_points);
	ClassDB::bind_method(D_METHOD("gpu_tables", "drawn"), &BeltLinesDrawNative::gpu_tables);
	ClassDB::bind_method(D_METHOD("stats"), &BeltLinesDrawNative::stats);
	ClassDB::bind_method(D_METHOD("reset_stats"), &BeltLinesDrawNative::reset_stats);
	ClassDB::bind_method(D_METHOD("tick"), &BeltLinesDrawNative::tick);
	ClassDB::bind_method(D_METHOD("block_of", "uid"), &BeltLinesDrawNative::block_of);
	ClassDB::bind_method(D_METHOD("item_debug", "uid"), &BeltLinesDrawNative::item_debug);
	ClassDB::bind_method(D_METHOD("set_threads", "on"), &BeltLinesDrawNative::set_threads);
	ClassDB::bind_method(D_METHOD("set_chunk", "n"), &BeltLinesDrawNative::set_chunk);
	ClassDB::bind_method(D_METHOD("set_frame_lean", "on"), &BeltLinesDrawNative::set_frame_lean);
	ClassDB::bind_method(D_METHOD("set_back_hold", "on"), &BeltLinesDrawNative::set_back_hold);
	ClassDB::bind_method(D_METHOD("set_back_cap", "cap"), &BeltLinesDrawNative::set_back_cap);
	ClassDB::bind_method(D_METHOD("get_back_cap"), &BeltLinesDrawNative::get_back_cap);
	ClassDB::bind_method(D_METHOD("set_smooth_mode", "mode"), &BeltLinesDrawNative::set_smooth_mode);
	ClassDB::bind_method(D_METHOD("get_smooth_mode"), &BeltLinesDrawNative::get_smooth_mode);
	ClassDB::bind_method(D_METHOD("get_smooth_mode_id"), &BeltLinesDrawNative::get_smooth_mode_id);
	ClassDB::bind_method(D_METHOD("set_pipe_depth", "depth"), &BeltLinesDrawNative::set_pipe_depth);
	ClassDB::bind_method(D_METHOD("get_pipe_depth"), &BeltLinesDrawNative::get_pipe_depth);
	ClassDB::bind_method(D_METHOD("get_pipe_depth_explicit"), &BeltLinesDrawNative::get_pipe_depth_explicit);
	ClassDB::bind_method(D_METHOD("get_staged_queued"), &BeltLinesDrawNative::get_staged_queued);
	ClassDB::bind_method(D_METHOD("get_presented_tick"), &BeltLinesDrawNative::get_presented_tick);
	ClassDB::bind_method(D_METHOD("get_presented_square"), &BeltLinesDrawNative::get_presented_square);
	ClassDB::bind_method(D_METHOD("is_attach_pending"), &BeltLinesDrawNative::is_attach_pending);
	ClassDB::bind_method(D_METHOD("get_last_force_full"), &BeltLinesDrawNative::get_last_force_full);
	ClassDB::bind_method(D_METHOD("gpu_stage_frame_meta", "lines", "drawn", "mv_on", "mv_max_band", "req_square"), &BeltLinesDrawNative::gpu_stage_frame_meta);
	ClassDB::bind_method(D_METHOD("gpu_worker_submit", "lines", "drawn", "mv_on", "mv_max_band", "req_square"), &BeltLinesDrawNative::gpu_worker_submit);
	ClassDB::bind_method(D_METHOD("gpu_worker_ready"), &BeltLinesDrawNative::gpu_worker_ready);
	ClassDB::bind_method(D_METHOD("gpu_worker_wait"), &BeltLinesDrawNative::gpu_worker_wait);
	ClassDB::bind_method(D_METHOD("gpu_worker_stop"), &BeltLinesDrawNative::gpu_worker_stop);
	ClassDB::bind_method(D_METHOD("set_gpu_shadow_on", "on"), &BeltLinesDrawNative::set_gpu_shadow_on);
	ClassDB::bind_method(D_METHOD("get_gpu_shadow_on"), &BeltLinesDrawNative::get_gpu_shadow_on);
	ClassDB::bind_method(D_METHOD("set_gpu_job_cfg", "on"), &BeltLinesDrawNative::set_gpu_job_cfg);
	ClassDB::bind_method(D_METHOD("get_gpu_job_cfg"), &BeltLinesDrawNative::get_gpu_job_cfg);
	ClassDB::bind_method(D_METHOD("set_gpu_presented_truth", "on"), &BeltLinesDrawNative::set_gpu_presented_truth);
	ClassDB::bind_method(D_METHOD("get_gpu_presented_truth"), &BeltLinesDrawNative::get_gpu_presented_truth);
	ClassDB::bind_method(D_METHOD("set_gpu_mv_fast", "on"), &BeltLinesDrawNative::set_gpu_mv_fast);
	ClassDB::bind_method(D_METHOD("get_gpu_mv_fast"), &BeltLinesDrawNative::get_gpu_mv_fast);
	ClassDB::bind_method(D_METHOD("set_gpu_mv_uid", "on"), &BeltLinesDrawNative::set_gpu_mv_uid);
	ClassDB::bind_method(D_METHOD("get_gpu_mv_uid"), &BeltLinesDrawNative::get_gpu_mv_uid);
	ClassDB::bind_method(D_METHOD("set_snap_delta", "on"), &BeltLinesDrawNative::set_snap_delta);
	ClassDB::bind_method(D_METHOD("get_snap_delta"), &BeltLinesDrawNative::get_snap_delta);
	ClassDB::bind_method(D_METHOD("set_gpu_worker_wtp", "on"), &BeltLinesDrawNative::set_gpu_worker_wtp);
	ClassDB::bind_method(D_METHOD("get_gpu_worker_wtp"), &BeltLinesDrawNative::get_gpu_worker_wtp);
	ClassDB::bind_method(D_METHOD("set_resync_prune", "on"), &BeltLinesDrawNative::set_resync_prune);
	ClassDB::bind_method(D_METHOD("get_resync_prune"), &BeltLinesDrawNative::get_resync_prune);
	ClassDB::bind_method(D_METHOD("set_relabel_resync", "on"), &BeltLinesDrawNative::set_relabel_resync);
	ClassDB::bind_method(D_METHOD("get_relabel_resync"), &BeltLinesDrawNative::get_relabel_resync);
	ClassDB::bind_method(D_METHOD("set_sweep_first", "on"), &BeltLinesDrawNative::set_sweep_first);
	ClassDB::bind_method(D_METHOD("set_line_at_index", "on"), &BeltLinesDrawNative::set_line_at_index);
	ClassDB::bind_method(D_METHOD("tables_hash"), &BeltLinesDrawNative::tables_hash_v);
	ClassDB::bind_method(D_METHOD("set_hist_keep", "on"), &BeltLinesDrawNative::set_hist_keep);
	ClassDB::bind_method(D_METHOD("set_dead_hold", "on"), &BeltLinesDrawNative::set_dead_hold);
	ClassDB::bind_method(D_METHOD("set_ease", "on"), &BeltLinesDrawNative::set_ease);
	ClassDB::bind_method(D_METHOD("get_ease"), &BeltLinesDrawNative::get_ease);
	ClassDB::bind_method(D_METHOD("set_ease_params", "max_ticks", "snap"), &BeltLinesDrawNative::set_ease_params);
	ClassDB::bind_method(D_METHOD("relabel", "a", "b"), &BeltLinesDrawNative::relabel);
	ClassDB::bind_method(D_METHOD("set_back_params", "hold_ticks", "glide", "slack"), &BeltLinesDrawNative::set_back_params);
	ClassDB::bind_method(D_METHOD("set_capture_yield", "on"), &BeltLinesDrawNative::set_capture_yield);
	ClassDB::bind_method(D_METHOD("set_yield_resync", "on"), &BeltLinesDrawNative::set_yield_resync);
	ClassDB::bind_method(D_METHOD("set_resync_touched", "on"), &BeltLinesDrawNative::set_resync_touched);
	ClassDB::bind_method(D_METHOD("set_patch_rehome", "on"), &BeltLinesDrawNative::set_patch_rehome);
	ClassDB::bind_method(D_METHOD("set_draw_jump", "tiles"), &BeltLinesDrawNative::set_draw_jump);
	ClassDB::bind_method(D_METHOD("set_draw_jump_hold", "on"), &BeltLinesDrawNative::set_draw_jump_hold);
	ClassDB::bind_method(D_METHOD("get_draw_jump_hold"), &BeltLinesDrawNative::get_draw_jump_hold);
	ClassDB::bind_method(D_METHOD("set_blend_limit", "on"), &BeltLinesDrawNative::set_blend_limit);
	ClassDB::bind_method(D_METHOD("get_blend_limit"), &BeltLinesDrawNative::get_blend_limit);
	ClassDB::bind_method(D_METHOD("set_rehome_partial", "on"), &BeltLinesDrawNative::set_rehome_partial);
	ClassDB::bind_method(D_METHOD("set_gone_ghost", "on"), &BeltLinesDrawNative::set_gone_ghost);
	ClassDB::bind_method(D_METHOD("set_turn_ghost", "on"), &BeltLinesDrawNative::set_turn_ghost);
	ClassDB::bind_method(D_METHOD("get_turn_ghost"), &BeltLinesDrawNative::get_turn_ghost);
	ClassDB::bind_method(D_METHOD("set_lines_seq_guard", "on"), &BeltLinesDrawNative::set_lines_seq_guard);
	ClassDB::bind_method(D_METHOD("get_lines_seq_guard"), &BeltLinesDrawNative::get_lines_seq_guard);
	ClassDB::bind_method(D_METHOD("set_gpu_audit_mode", "mode"), &BeltLinesDrawNative::set_gpu_audit_mode);
	ClassDB::bind_method(D_METHOD("get_gpu_audit_mode"), &BeltLinesDrawNative::get_gpu_audit_mode);
	ClassDB::bind_method(D_METHOD("gpu_audit_uploaded", "drawn_tick"), &BeltLinesDrawNative::gpu_audit_uploaded, DEFVAL(-1.0));
	ClassDB::bind_method(D_METHOD("get_draw_jump"), &BeltLinesDrawNative::get_draw_jump);
	ClassDB::bind_method(D_METHOD("set_view", "x0", "z0", "x1", "z1"), &BeltLinesDrawNative::set_view);
	ClassDB::bind_method(D_METHOD("clear_view"), &BeltLinesDrawNative::clear_view);
	ClassDB::bind_method(D_METHOD("set_draw_square", "sx", "sz", "r"), &BeltLinesDrawNative::set_draw_square);
	ClassDB::bind_method(D_METHOD("clear_draw_square"), &BeltLinesDrawNative::clear_draw_square);
	ClassDB::bind_method(D_METHOD("set_seam_hold", "on"), &BeltLinesDrawNative::set_seam_hold);
	ClassDB::bind_method(D_METHOD("get_seam_hold"), &BeltLinesDrawNative::get_seam_hold);
	ClassDB::bind_method(D_METHOD("set_seam_hold_state", "outer_sq", "ready_chunks"), &BeltLinesDrawNative::set_seam_hold_state);
	ClassDB::bind_method(D_METHOD("clear_seam_hold_state"), &BeltLinesDrawNative::clear_seam_hold_state);
	ClassDB::bind_method(D_METHOD("set_playback_live", "source"), &BeltLinesDrawNative::set_playback_live);
	ClassDB::bind_method(D_METHOD("set_live_trace", "on"), &BeltLinesDrawNative::set_live_trace);
	ClassDB::bind_method(D_METHOD("live_trace", "rect"), &BeltLinesDrawNative::live_trace, DEFVAL(PackedFloat64Array()));
	ClassDB::bind_method(D_METHOD("live_covered"), &BeltLinesDrawNative::live_covered);
	ClassDB::bind_method(D_METHOD("load_playback", "path"), &BeltLinesDrawNative::load_playback);
	ClassDB::bind_method(D_METHOD("set_playback_reached", "tick"), &BeltLinesDrawNative::set_playback_reached);
	ClassDB::bind_method(D_METHOD("playback_stats"), &BeltLinesDrawNative::playback_stats);
}
