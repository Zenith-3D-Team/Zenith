// BeltItemsNative: see the header. GPL-3.0.
#include "belt_items_native.h"

#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/shader_material.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <utility>

using namespace godot;

namespace {

constexpr int STRIDE = 16; // item_cards.gd STRIDE
constexpr double PI_VAL = 3.14159265358979323846;
constexpr double MAX_LOD_LINES = 1080.0;
constexpr double LOD_DIST_PX_1 = 36.0;
constexpr double LOD_DIST_PX_2 = 18.0;
constexpr double LOD_D1_MIN = 8.0;
constexpr double LOD_D1_MAX = 144.0;
constexpr double LOD_D2_GAP = 10.0;
constexpr double LOD_D2_MAX = 260.0;
constexpr double LOD0_FADE_RATIO = 0.60;
constexpr double LOD1_FADE_RATIO = 0.70;
constexpr double LOD_JITTER_SHARE = 0.14;
constexpr double LOD1_JITTER_MAX = 5.0;
constexpr double LOD2_JITTER_MAX = 8.0;
constexpr double CHAR_LOD_D1 = 28.0;
constexpr double CHAR_LOD_D2 = 56.0;
constexpr double LOD_ZOOM_STEP = 4.0;
constexpr double BAND_AABB_PAD = 1.5;

void extract_mat_ids(const Array &mats, std::vector<uint64_t> &out) {
	out.clear();
	out.reserve(size_t(mats.size()));
	for (int64_t i = 0; i < mats.size(); ++i) {
		Object *o = mats[i];
		if (o != nullptr) {
			out.push_back(uint64_t(o->get_instance_id()));
		}
	}
}

} // namespace

BeltItemsNative::BeltItemsNative() {
	sn_belt_base_ = StringName("belt_base");
	sn_belt_tex_ = StringName("belt_tex");
	sn_belt_variants_ = StringName("belt_variants");
	sn_belt_variant_ = StringName("belt_variant");
	sn_lod_min_sq_ = StringName("lod_min_sq");
	sn_lod_max_sq_ = StringName("lod_max_sq");
	sn_lod_jitter_ = StringName("lod_jitter");
	sn_lod_fade_start_ = StringName("lod_fade_start");
	sn_lod_fade_end_ = StringName("lod_fade_end");
}

namespace {

inline Ref<MultiMesh> resolve_valid_multimesh(uint64_t object_id, int cap, const AABB &bounds) {
	Object *o = UtilityFunctions::instance_from_id((int64_t)object_id);
	MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(o);
	if (mmi == nullptr || !mmi->is_visible()) {
		return Ref<MultiMesh>();
	}
	Ref<MultiMesh> mm = mmi->get_multimesh();
	if (mm.is_null() || mm->get_instance_count() != cap || mm->get_custom_aabb() != bounds) {
		return Ref<MultiMesh>();
	}
	return mm;
}

inline void write_draw_slot(float *dst, const Vector3 &p, const Vector3 &lift, float yaw) {
	const float c = std::cos(yaw);
	const float s = std::sin(yaw);
	dst[0] = c;
	dst[1] = 0.0f;
	dst[2] = s;
	dst[3] = (float)(p.x + lift.x);
	dst[4] = 0.0f;
	dst[5] = 1.0f;
	dst[6] = 0.0f;
	dst[7] = (float)(p.y + lift.y);
	dst[8] = -s;
	dst[9] = 0.0f;
	dst[10] = c;
	dst[11] = (float)(p.z + lift.z);
	dst[12] = 0.0f;
	dst[13] = 0.0f;
	dst[14] = 0.0f;
	dst[15] = 0.0f;
}

} // namespace

void BeltItemsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("register_kind", "key", "object_id", "cap", "mask", "nonzero", "bounds", "epoch"), &BeltItemsNative::register_kind);
	ClassDB::bind_method(D_METHOD("register_kind_variants", "key", "object_id", "extra_ids", "cap", "mask", "nonzero", "bounds", "epoch"), &BeltItemsNative::register_kind_variants);
	ClassDB::bind_method(D_METHOD("register_kind_full", "key", "object_id", "extra_ids", "smmi_id", "has_sent_buf", "last_buf_hash", "has_buf_hash", "cap", "mask", "nonzero", "bounds", "epoch"), &BeltItemsNative::register_kind_full);
	ClassDB::bind_method(D_METHOD("unregister_kind", "key"), &BeltItemsNative::unregister_kind);
	ClassDB::bind_method(D_METHOD("clear"), &BeltItemsNative::clear);
	ClassDB::bind_method(D_METHOD("try_put", "key", "buf", "visible_count", "cap", "bounds", "mask", "epoch"), &BeltItemsNative::try_put);
	ClassDB::bind_method(D_METHOD("try_put_mv", "key", "buf", "visible_count", "cap", "bounds", "mask", "changed", "mv_skip_clean", "has_shadow_proxy", "shadow_vis_ok", "epoch"), &BeltItemsNative::try_put_mv);
	ClassDB::bind_method(D_METHOD("get_mv_hash_passes"), &BeltItemsNative::get_mv_hash_passes);
	ClassDB::bind_method(D_METHOD("reset_mv_hash_passes"), &BeltItemsNative::reset_mv_hash_passes);
	ClassDB::bind_method(D_METHOD("get_mv_last_hash", "key"), &BeltItemsNative::get_mv_last_hash);
	ClassDB::bind_method(D_METHOD("pack_draw_batch", "positions", "yaws", "lift", "buf"), &BeltItemsNative::pack_draw_batch);
	ClassDB::bind_method(D_METHOD("pack_draw_arrays", "positions", "yaws", "lift", "buf"), &BeltItemsNative::pack_draw_arrays);
	ClassDB::bind_method(D_METHOD("registered_count"), &BeltItemsNative::registered_count);

	ClassDB::bind_method(D_METHOD("sync_draw_epoch", "epoch"), &BeltItemsNative::sync_draw_epoch);
	ClassDB::bind_method(D_METHOD("register_draw_kind", "key", "mmi_id", "lift", "epoch"), &BeltItemsNative::register_draw_kind);
	ClassDB::bind_method(D_METHOD("set_draw_kind_lift", "key", "lift"), &BeltItemsNative::set_draw_kind_lift);
	ClassDB::bind_method(D_METHOD("mark_draw_kind_dirty", "key"), &BeltItemsNative::mark_draw_kind_dirty);
	ClassDB::bind_method(D_METHOD("unregister_draw_kind", "key"), &BeltItemsNative::unregister_draw_kind);
	ClassDB::bind_method(D_METHOD("draw_groups", "groups", "yaws", "epoch"), &BeltItemsNative::draw_groups);
	ClassDB::bind_method(D_METHOD("draw_packed_flat", "keys", "counts", "positions", "yaws", "epoch"), &BeltItemsNative::draw_packed_flat);
	ClassDB::bind_method(D_METHOD("export_draw_buffers", "dst"), &BeltItemsNative::export_draw_buffers);

	ClassDB::bind_method(D_METHOD("identity_buf", "cap"), &BeltItemsNative::identity_buf);
	ClassDB::bind_method(D_METHOD("sync_records_mmi", "mmi", "base", "n", "cap", "bounds", "record_tex"), &BeltItemsNative::sync_records_mmi);
	ClassDB::bind_method(D_METHOD("mark_needs_identity", "mmi_id"), &BeltItemsNative::mark_needs_identity);
	ClassDB::bind_method(D_METHOD("clear_needs_identity", "mmi_id"), &BeltItemsNative::clear_needs_identity);
	ClassDB::bind_method(D_METHOD("has_needs_identity", "mmi_id"), &BeltItemsNative::has_needs_identity);
	ClassDB::bind_method(D_METHOD("clear_identity_tracking"), &BeltItemsNative::clear_identity_tracking);
	ClassDB::bind_method(D_METHOD("invalidate_records_sync"), &BeltItemsNative::invalidate_records_sync);
	ClassDB::bind_method(D_METHOD("set_param_dedup", "on"), &BeltItemsNative::set_param_dedup);
	ClassDB::bind_method(D_METHOD("get_param_dedup"), &BeltItemsNative::get_param_dedup);
	ClassDB::bind_method(D_METHOD("get_param_writes"), &BeltItemsNative::get_param_writes);
	ClassDB::bind_method(D_METHOD("reset_param_writes"), &BeltItemsNative::reset_param_writes);

	ClassDB::bind_method(D_METHOD("register_records", "key", "mmi_id", "smmi_id", "band", "variants", "active_now", "is_loading", "has_dist_lod", "dist_mask", "dist_vis", "is_lat_sub", "smmi_vis", "var_mmi_ids", "var_extra_lat", "epoch"), &BeltItemsNative::register_records);
	ClassDB::bind_method(D_METHOD("unregister_records", "key"), &BeltItemsNative::unregister_records);
	ClassDB::bind_method(D_METHOD("try_put_records", "key", "base", "n", "cap", "bounds", "record_tex", "active_now", "lod_band_mask", "want_shadow", "epoch", "allow_fast_skip"), &BeltItemsNative::try_put_records, DEFVAL(true));

	ClassDB::bind_static_method("BeltItemsNative", D_METHOD("calc_distance_thresholds", "geom_lod_enabled", "scale", "has_cam", "is_ortho", "fov", "cam_size", "vp_h"), &BeltItemsNative::calc_distance_thresholds);
	ClassDB::bind_static_method("BeltItemsNative", D_METHOD("calc_character_thresholds", "geom_lod_enabled", "scale"), &BeltItemsNative::calc_character_thresholds);
	ClassDB::bind_static_method("BeltItemsNative", D_METHOD("calc_zoom_character_thresholds", "geom_lod_enabled", "scale", "zoom_mode", "has_cam", "is_ortho", "fov", "cam_size", "vp_h", "cam_pos", "anchor"), &BeltItemsNative::calc_zoom_character_thresholds);
	ClassDB::bind_static_method("BeltItemsNative", D_METHOD("calc_lod_jitters", "d1", "d2", "lod_blend"), &BeltItemsNative::calc_lod_jitters);
	ClassDB::bind_static_method("BeltItemsNative", D_METHOD("calc_lod_mask", "d1", "d2", "lod_blend", "forced_tier", "pos", "bounds", "has_bounds"), &BeltItemsNative::calc_lod_mask);

	ClassDB::bind_method(D_METHOD("register_dist_lod_mats", "key", "has_b2", "same_01", "b1_uses_pic", "b2_is_proxy", "b0_mats", "b1_mats", "b2_mats", "epoch"), &BeltItemsNative::register_dist_lod_mats);
	ClassDB::bind_method(D_METHOD("register_split_lod_mats", "key", "band", "same_01", "b1_uses_pic", "b2_is_proxy", "mats", "epoch"), &BeltItemsNative::register_split_lod_mats);
	ClassDB::bind_method(D_METHOD("unregister_lod_mats", "key"), &BeltItemsNative::unregister_lod_mats);
	ClassDB::bind_method(D_METHOD("clear_lod_mats"), &BeltItemsNative::clear_lod_mats);
	ClassDB::bind_method(D_METHOD("sync_lod_uniforms", "d1", "d2", "d1_sq", "d2_sq", "lod_blend", "epoch"), &BeltItemsNative::sync_lod_uniforms);
	ClassDB::bind_method(D_METHOD("sync_dist_entry_uniforms_now", "b0_mats", "b1_mats", "b2_mats", "has_b2", "same_01", "b1_uses_pic", "b2_is_proxy", "d1", "d2", "d1_sq", "d2_sq", "lod_blend"), &BeltItemsNative::sync_dist_entry_uniforms_now);
	ClassDB::bind_method(D_METHOD("sync_split_entry_uniforms_now", "mats", "band", "same_01", "b1_uses_pic", "b2_is_proxy", "d1", "d2", "lod_blend"), &BeltItemsNative::sync_split_entry_uniforms_now);
}

void BeltItemsNative::register_kind(int64_t key, int64_t object_id, int cap, int mask, bool nonzero, const AABB &bounds, int64_t p_epoch) {
	register_kind_full(key, object_id, PackedInt64Array(), 0, false, 0, false, cap, mask, nonzero, bounds, p_epoch);
}

void BeltItemsNative::register_kind_variants(int64_t key, int64_t object_id, const PackedInt64Array &extra_ids, int cap, int mask, bool nonzero, const AABB &bounds, int64_t p_epoch) {
	register_kind_full(key, object_id, extra_ids, 0, false, 0, false, cap, mask, nonzero, bounds, p_epoch);
}

void BeltItemsNative::register_kind_full(int64_t key, int64_t object_id, const PackedInt64Array &extra_ids, int64_t smmi_id,
		bool has_sent_buf, int64_t last_buf_hash, bool has_buf_hash, int cap, int mask, bool nonzero,
		const AABB &bounds, int64_t p_epoch) {
	if (p_epoch != epoch) {
		regs.clear();
		epoch = p_epoch;
	}
	Reg r;
	r.object_id = (uint64_t)object_id;
	r.extra_object_ids.reserve((size_t)extra_ids.size());
	for (int64_t i = 0; i < extra_ids.size(); i++) {
		int64_t eid = extra_ids[i];
		if (eid != 0) {
			r.extra_object_ids.push_back((uint64_t)eid);
		}
	}
	r.smmi_id = (uint64_t)smmi_id;
	r.has_sent_buf = has_sent_buf;
	r.last_buf_hash = (uint32_t)last_buf_hash;
	r.has_buf_hash = has_buf_hash;
	r.cap = cap;
	r.mask = mask;
	r.nonzero = nonzero;
	r.bounds = bounds;
	regs[key] = std::move(r);
}

void BeltItemsNative::unregister_kind(int64_t key) {
	regs.erase(key);
}

void BeltItemsNative::clear() {
	regs.clear();
	draw_kinds_.clear();
	draw_epoch_ = -1;
	rec_regs_.clear();
	needs_identity_.clear();
	mmi_params_.clear();
	dist_mats_.clear();
	split_mats_.clear();
}

int BeltItemsNative::try_put(int64_t key, const PackedFloat32Array &buf, int visible_count, int cap, const AABB &bounds, int mask, int64_t p_epoch) {
	if (p_epoch != epoch) {
		regs.clear();
		epoch = p_epoch;
		return 0;
	}
	auto it = regs.find(key);
	if (it == regs.end()) {
		return 0;
	}
	const Reg &r = it->second;
	if (r.cap != cap || r.mask != mask || r.nonzero != (visible_count > 0) || r.bounds != bounds || cap <= 0) {
		return 0;
	}
	const size_t total = 1 + r.extra_object_ids.size();
	Ref<MultiMesh> stack_mms[16];
	std::vector<Ref<MultiMesh>> heap_mms;
	Ref<MultiMesh> *mms = stack_mms;
	if (total > 16) {
		heap_mms.resize(total);
		mms = heap_mms.data();
	}
	mms[0] = resolve_valid_multimesh(r.object_id, cap, bounds);
	if (mms[0].is_null()) {
		return 0;
	}
	for (size_t i = 0; i < r.extra_object_ids.size(); i++) {
		mms[1 + i] = resolve_valid_multimesh(r.extra_object_ids[i], cap, bounds);
		if (mms[1 + i].is_null()) {
			return 0;
		}
	}
	const bool upload = (buf.size() == (int64_t)cap * STRIDE);
	RenderingServer *rs = upload ? RenderingServer::get_singleton() : nullptr;
	for (size_t i = 0; i < total; i++) {
		MultiMesh *mm = mms[i].ptr();
		if (upload) {
			rs->multimesh_set_buffer(mm->get_rid(), buf);
		}
		if (mm->get_visible_instance_count() != visible_count) {
			mm->set_visible_instance_count(visible_count);
		}
	}
	return upload ? (1 + (int)total) : 1;
}

int BeltItemsNative::try_put_mv(int64_t key, const PackedFloat32Array &buf, int visible_count, int cap,
		const AABB &bounds, int mask, int changed, bool mv_skip_clean, bool has_shadow_proxy,
		bool shadow_vis_ok, int64_t p_epoch) {
	unregister_records(key);
	if (p_epoch != epoch) {
		regs.clear();
		epoch = p_epoch;
		return 0;
	}
	auto it = regs.find(key);
	if (it == regs.end()) {
		return 0;
	}
	Reg &r = it->second;
	if (r.cap != cap || r.mask != mask || r.nonzero != (visible_count > 0) || r.bounds != bounds || cap <= 0) {
		return 0;
	}
	if ((r.smmi_id != 0) != has_shadow_proxy) {
		return 0;
	}
	const size_t total = 1 + r.extra_object_ids.size();
	Ref<MultiMesh> stack_mms[16];
	std::vector<Ref<MultiMesh>> heap_mms;
	Ref<MultiMesh> *mms = stack_mms;
	if (total > 16) {
		heap_mms.resize(total);
		mms = heap_mms.data();
	}
	mms[0] = resolve_valid_multimesh(r.object_id, cap, bounds);
	if (mms[0].is_null()) {
		return 0;
	}
	for (size_t i = 0; i < r.extra_object_ids.size(); i++) {
		mms[1 + i] = resolve_valid_multimesh(r.extra_object_ids[i], cap, bounds);
		if (mms[1 + i].is_null()) {
			return 0;
		}
	}
	MultiMeshInstance3D *smmi = nullptr;
	if (r.smmi_id != 0) {
		smmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)r.smmi_id));
		if (smmi == nullptr) {
			return 0;
		}
	}
	const bool buf_ok = (buf.size() == (int64_t)cap * STRIDE);
	const bool hashed_now = (mv_skip_clean && visible_count > 0 && buf_ok && changed < 0);
	bool upload = buf_ok;
	if (mv_skip_clean && visible_count > 0 && buf_ok) {
		if (changed == 0) {
			if (r.has_sent_buf) {
				upload = false;
			}
		} else if (changed < 0) {
			const uint32_t sig = Variant(buf).hash();
			mv_hash_passes_++;
			if (r.has_buf_hash && r.last_buf_hash == sig) {
				upload = false;
			} else {
				r.last_buf_hash = sig;
				r.has_buf_hash = true;
			}
		}
	}
	RenderingServer *rs = upload ? RenderingServer::get_singleton() : nullptr;
	for (size_t i = 0; i < total; i++) {
		MultiMesh *mm = mms[i].ptr();
		if (upload) {
			rs->multimesh_set_buffer(mm->get_rid(), buf);
		}
		if (mm->get_visible_instance_count() != visible_count) {
			mm->set_visible_instance_count(visible_count);
		}
	}
	if (upload) {
		r.has_sent_buf = true;
		if (!hashed_now) {
			r.has_buf_hash = false;
		}
	}
	if (smmi != nullptr && smmi->is_visible() != shadow_vis_ok) {
		smmi->set_visible(shadow_vis_ok);
	}
	if (!draw_kinds_.empty()) {
		mark_draw_kind_dirty(key);
	}
	return upload ? (1 + (int)total) : 1;
}

int64_t BeltItemsNative::get_mv_last_hash(int64_t key) const {
	auto it = regs.find(key);
	if (it != regs.end() && it->second.has_buf_hash) {
		return int64_t(it->second.last_buf_hash);
	}
	return -1;
}

PackedFloat32Array BeltItemsNative::pack_draw_batch(const PackedVector3Array &positions, const PackedFloat32Array &yaws, const Vector3 &lift, const PackedFloat32Array &buf) const {
	PackedFloat32Array out = buf;
	const int64_t n = positions.size();
	const int64_t need = n * STRIDE;
	if (out.size() < need) {
		out.resize(need);
	}
	if (n <= 0) {
		return out;
	}
	const Vector3 *pos_ptr = positions.ptr();
	const float *yaw_ptr = yaws.ptr();
	const int64_t ny = yaws.size();
	float *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const float yaw = (i < ny) ? yaw_ptr[i] : 0.0f;
		write_draw_slot(w + i * STRIDE, pos_ptr[i], lift, yaw);
	}
	return out;
}

PackedFloat32Array BeltItemsNative::pack_draw_arrays(const Array &positions, const Array &yaws, const Vector3 &lift, const PackedFloat32Array &buf) const {
	PackedFloat32Array out = buf;
	const int64_t n = positions.size();
	const int64_t need = n * STRIDE;
	if (out.size() < need) {
		out.resize(need);
	}
	if (n <= 0) {
		return out;
	}
	const int64_t ny = yaws.size();
	float *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const Vector3 p = positions[i];
		const float yaw = (i < ny) ? (float)(double)yaws[i] : 0.0f;
		write_draw_slot(w + i * STRIDE, p, lift, yaw);
	}
	return out;
}

void BeltItemsNative::sync_draw_epoch(int64_t p_epoch) {
	if (p_epoch != draw_epoch_) {
		draw_kinds_.clear();
		draw_epoch_ = p_epoch;
	}
}

void BeltItemsNative::register_draw_kind(int64_t key, int64_t mmi_id, const Vector3 &lift, int64_t p_epoch) {
	if (p_epoch != draw_epoch_) {
		draw_kinds_.clear();
		draw_epoch_ = p_epoch;
	}
	DrawKindReg &reg = draw_kinds_[key];
	if (reg.mmi_id != (uint64_t)mmi_id) {
		reg.mmi_id = (uint64_t)mmi_id;
		reg.buf = PackedFloat32Array();
		reg.last_vis = -1;
	}
	reg.lift = lift;
}

void BeltItemsNative::set_draw_kind_lift(int64_t key, const Vector3 &lift) {
	auto it = draw_kinds_.find(key);
	if (it != draw_kinds_.end()) {
		it->second.lift = lift;
	}
}

void BeltItemsNative::mark_draw_kind_dirty(int64_t key) {
	auto it = draw_kinds_.find(key);
	if (it != draw_kinds_.end()) {
		it->second.last_vis = -1;
	}
}

void BeltItemsNative::unregister_draw_kind(int64_t key) {
	draw_kinds_.erase(key);
}

Array BeltItemsNative::draw_groups(const Dictionary &groups, const Dictionary &yaws, int64_t p_epoch) {
	Array res;
	PackedInt64Array missing;
	if (p_epoch != draw_epoch_) {
		res.push_back((int64_t)-1);
		res.push_back(missing);
		return res;
	}
	const Array keys = groups.keys();
	const int64_t nk = keys.size();
	for (int64_t ki = 0; ki < nk; ki++) {
		const int64_t kid = (int64_t)keys[ki];
		auto it = draw_kinds_.find(kid);
		if (it == draw_kinds_.end()) {
			missing.push_back(kid);
			continue;
		}
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)it->second.mmi_id));
		if (mmi == nullptr || mmi->get_multimesh().is_null()) {
			draw_kinds_.erase(it);
			missing.push_back(kid);
		}
	}
	if (!missing.is_empty()) {
		res.push_back((int64_t)0);
		res.push_back(missing);
		return res;
	}
	const uint64_t gen = ++draw_gen_;
	int64_t uploaded_bytes = 0;
	RenderingServer *rs = RenderingServer::get_singleton();
	for (int64_t ki = 0; ki < nk; ki++) {
		const Variant k_var = keys[ki];
		const int64_t kid = (int64_t)k_var;
		auto it = draw_kinds_.find(kid);
		if (it == draw_kinds_.end()) {
			continue;
		}
		DrawKindReg &reg = it->second;
		reg.last_seen_gen = gen;
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)reg.mmi_id));
		if (mmi == nullptr) {
			continue;
		}
		Ref<MultiMesh> mm = mmi->get_multimesh();
		if (mm.is_null()) {
			continue;
		}
		const Variant pv = groups[k_var];
		int64_t n = 0;
		const bool pv_packed = (pv.get_type() == Variant::PACKED_VECTOR3_ARRAY);
		PackedVector3Array p_packed;
		Array p_arr;
		if (pv_packed) {
			p_packed = pv;
			n = p_packed.size();
		} else if (pv.get_type() == Variant::ARRAY) {
			p_arr = pv;
			n = p_arr.size();
		}
		if (mm->get_instance_count() < n) {
			mm->set_visible_instance_count(0);
			mm->set_instance_count(std::max<int>((int)n, mm->get_instance_count() * 2));
		}
		const int64_t need = int64_t(mm->get_instance_count()) * STRIDE;
		if (reg.buf.size() != need) {
			reg.buf.resize(need);
		}
		if (n > 0) {
			float *w = reg.buf.ptrw();
			const bool has_yaws = yaws.has(k_var);
			if (pv_packed) {
				const Vector3 *pp = p_packed.ptr();
				if (has_yaws && yaws[k_var].get_type() == Variant::PACKED_FLOAT32_ARRAY) {
					const PackedFloat32Array yp = yaws[k_var];
					const float *yptr = yp.ptr();
					const int64_t ny = yp.size();
					for (int64_t i = 0; i < n; i++) {
						write_draw_slot(w + i * STRIDE, pp[i], reg.lift, (i < ny) ? yptr[i] : 0.0f);
					}
				} else {
					const Array ya = has_yaws ? Array(yaws[k_var]) : Array();
					const int64_t ny = ya.size();
					for (int64_t i = 0; i < n; i++) {
						const float yaw = (i < ny) ? (float)(double)ya[i] : 0.0f;
						write_draw_slot(w + i * STRIDE, pp[i], reg.lift, yaw);
					}
				}
			} else {
				const Array ya = has_yaws ? Array(yaws[k_var]) : Array();
				const int64_t ny = ya.size();
				for (int64_t i = 0; i < n; i++) {
					const Vector3 p = p_arr[i];
					const float yaw = (i < ny) ? (float)(double)ya[i] : 0.0f;
					write_draw_slot(w + i * STRIDE, p, reg.lift, yaw);
				}
			}
			if (rs != nullptr) {
				rs->multimesh_set_buffer(mm->get_rid(), reg.buf);
			} else {
				mm->set_buffer(reg.buf);
			}
			uploaded_bytes += int64_t(reg.buf.size()) * 4;
		}
		if (mm->get_visible_instance_count() != (int)n) {
			mm->set_visible_instance_count((int)n);
		}
		reg.last_vis = (int)n;
	}
	for (auto &kv : draw_kinds_) {
		DrawKindReg &reg = kv.second;
		if (reg.last_seen_gen == gen || reg.last_vis == 0) {
			continue;
		}
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)reg.mmi_id));
		if (mmi != nullptr) {
			Ref<MultiMesh> mm = mmi->get_multimesh();
			if (mm.is_valid() && mm->get_visible_instance_count() != 0) {
				mm->set_visible_instance_count(0);
			}
		}
		reg.last_vis = 0;
	}
	res.push_back(uploaded_bytes);
	res.push_back(missing);
	return res;
}

Array BeltItemsNative::draw_packed_flat(const PackedInt64Array &keys, const PackedInt32Array &counts,
		const PackedVector3Array &positions, const PackedFloat32Array &yaws, int64_t p_epoch) {
	Array res;
	PackedInt64Array missing;
	if (p_epoch != draw_epoch_) {
		res.push_back((int64_t)-1);
		res.push_back(missing);
		return res;
	}
	const int64_t nk = std::min(keys.size(), counts.size());
	const int64_t *kptr = keys.ptr();
	const int32_t *cptr = counts.ptr();
	for (int64_t ki = 0; ki < nk; ki++) {
		const int64_t kid = kptr[ki];
		auto it = draw_kinds_.find(kid);
		if (it == draw_kinds_.end()) {
			missing.push_back(kid);
			continue;
		}
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)it->second.mmi_id));
		if (mmi == nullptr || mmi->get_multimesh().is_null()) {
			draw_kinds_.erase(it);
			missing.push_back(kid);
		}
	}
	if (!missing.is_empty()) {
		res.push_back((int64_t)0);
		res.push_back(missing);
		return res;
	}
	const uint64_t gen = ++draw_gen_;
	int64_t uploaded_bytes = 0;
	const int64_t np = positions.size();
	const int64_t ny = yaws.size();
	const Vector3 *pptr = positions.ptr();
	const float *yptr = yaws.ptr();
	RenderingServer *rs = RenderingServer::get_singleton();
	int64_t offset = 0;
	for (int64_t ki = 0; ki < nk; ki++) {
		const int64_t kid = kptr[ki];
		const int64_t raw_n = std::max<int64_t>(0, cptr[ki]);
		const int64_t n = std::min(raw_n, std::max<int64_t>(0, np - offset));
		auto it = draw_kinds_.find(kid);
		if (it == draw_kinds_.end()) {
			offset += raw_n;
			continue;
		}
		DrawKindReg &reg = it->second;
		reg.last_seen_gen = gen;
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)reg.mmi_id));
		if (mmi == nullptr) {
			offset += raw_n;
			continue;
		}
		Ref<MultiMesh> mm = mmi->get_multimesh();
		if (mm.is_null()) {
			offset += raw_n;
			continue;
		}
		if (mm->get_instance_count() < n) {
			mm->set_visible_instance_count(0);
			mm->set_instance_count(std::max<int>((int)n, mm->get_instance_count() * 2));
		}
		const int64_t need = int64_t(mm->get_instance_count()) * STRIDE;
		if (reg.buf.size() != need) {
			reg.buf.resize(need);
		}
		if (n > 0) {
			float *w = reg.buf.ptrw();
			for (int64_t i = 0; i < n; i++) {
				const int64_t idx = offset + i;
				const float yaw = (idx < ny) ? yptr[idx] : 0.0f;
				write_draw_slot(w + i * STRIDE, pptr[idx], reg.lift, yaw);
			}
			if (rs != nullptr) {
				rs->multimesh_set_buffer(mm->get_rid(), reg.buf);
			} else {
				mm->set_buffer(reg.buf);
			}
			uploaded_bytes += int64_t(reg.buf.size()) * 4;
		}
		if (mm->get_visible_instance_count() != (int)n) {
			mm->set_visible_instance_count((int)n);
		}
		reg.last_vis = (int)n;
		offset += raw_n;
	}
	for (auto &kv : draw_kinds_) {
		DrawKindReg &reg = kv.second;
		if (reg.last_seen_gen == gen || reg.last_vis == 0) {
			continue;
		}
		MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id((int64_t)reg.mmi_id));
		if (mmi != nullptr) {
			Ref<MultiMesh> mm = mmi->get_multimesh();
			if (mm.is_valid() && mm->get_visible_instance_count() != 0) {
				mm->set_visible_instance_count(0);
			}
		}
		reg.last_vis = 0;
	}
	res.push_back(uploaded_bytes);
	res.push_back(missing);
	return res;
}

void BeltItemsNative::export_draw_buffers(Dictionary dst) const {
	for (const auto &kv : draw_kinds_) {
		if (!kv.second.buf.is_empty()) {
			dst[kv.first] = kv.second.buf;
		}
	}
}

PackedFloat32Array BeltItemsNative::identity_buf(int cap) {
	if (cap <= 0) {
		return PackedFloat32Array();
	}
	auto it = id_bufs_.find(cap);
	if (it != id_bufs_.end()) {
		return it->second;
	}
	PackedFloat32Array buf;
	const int64_t total = int64_t(cap) * STRIDE;
	buf.resize(total);
	float *w = buf.ptrw();
	static const float ONE[STRIDE] = {
		1.0f, 0.0f, 0.0f, 0.0f,
		0.0f, 1.0f, 0.0f, 0.0f,
		0.0f, 0.0f, 1.0f, 0.0f,
		0.0f, 0.0f, 0.0f, 0.0f
	};
	std::memcpy(w, ONE, sizeof(ONE));
	int64_t filled = STRIDE;
	while (filled < total) {
		const int64_t chunk = std::min(filled, total - filled);
		std::memcpy(w + filled, w, size_t(chunk) * sizeof(float));
		filled += chunk;
	}
	id_bufs_.emplace(cap, buf);
	return buf;
}

int64_t BeltItemsNative::sync_records_mmi_ptr(MultiMeshInstance3D *mmi, int base, int n, int cap, const AABB &bounds, int record_tex) {
	if (mmi == nullptr) {
		return 0;
	}
	Ref<MultiMesh> mm = mmi->get_multimesh();
	if (mm.is_null()) {
		return 0;
	}
	int64_t bytes = 0;
	const uint64_t oid = uint64_t(mmi->get_instance_id());
	const bool had_needs = needs_identity_.erase(oid) > 0;
	const bool resized = mm->get_instance_count() != cap;
	if (had_needs || resized) {
		mmi_params_.erase(oid);
	}
	if (resized || had_needs) {
		if (resized) {
			mm->set_visible_instance_count(0);
			mm->set_instance_count(cap);
		}
		if (cap > 0) {
			const PackedFloat32Array id_buf = identity_buf(cap);
			mm->set_buffer(id_buf);
			bytes = int64_t(id_buf.size()) * 4;
		}
	}
	if (mm->get_custom_aabb() != bounds) {
		mm->set_custom_aabb(bounds);
	}
	if (mm->get_visible_instance_count() != n) {
		mm->set_visible_instance_count(n);
	}
	if (!param_dedup_) {
		mmi->set_instance_shader_parameter(sn_belt_base_, base);
		param_writes_++;
		if (record_tex != 0) {
			mmi->set_instance_shader_parameter(sn_belt_tex_, record_tex);
			param_writes_++;
		}
	} else {
		MmiParamCache &pc = mmi_params_[oid];
		if (!pc.has_base || pc.base != base) {
			mmi->set_instance_shader_parameter(sn_belt_base_, base);
			pc.base = base;
			pc.has_base = true;
			param_writes_++;
		}
		if (record_tex != 0 && (!pc.has_tex || pc.tex != record_tex)) {
			mmi->set_instance_shader_parameter(sn_belt_tex_, record_tex);
			pc.tex = record_tex;
			pc.has_tex = true;
			param_writes_++;
		}
	}
	return bytes;
}

int64_t BeltItemsNative::sync_records_mmi(Object *mmi_obj, int base, int n, int cap, const AABB &bounds, int record_tex) {
	return sync_records_mmi_ptr(Object::cast_to<MultiMeshInstance3D>(mmi_obj), base, n, cap, bounds, record_tex);
}

void BeltItemsNative::mark_needs_identity(int64_t mmi_id) {
	needs_identity_.insert(uint64_t(mmi_id));
	mmi_params_.erase(uint64_t(mmi_id));
}

void BeltItemsNative::clear_needs_identity(int64_t mmi_id) {
	needs_identity_.erase(uint64_t(mmi_id));
}

bool BeltItemsNative::has_needs_identity(int64_t mmi_id) const {
	return needs_identity_.count(uint64_t(mmi_id)) > 0;
}

void BeltItemsNative::clear_identity_tracking() {
	needs_identity_.clear();
	mmi_params_.clear();
	invalidate_records_sync();
}

void BeltItemsNative::invalidate_records_sync() {
	for (auto &kv : rec_regs_) {
		kv.second.last_synced = false;
	}
}

void BeltItemsNative::set_param_dedup(bool on) {
	if (param_dedup_ == on) {
		return;
	}
	param_dedup_ = on;
	mmi_params_.clear();
	invalidate_records_sync();
}

void BeltItemsNative::register_records(int64_t key, int64_t mmi_id, int64_t smmi_id, int band, int variants,
		bool active_now, bool is_loading, bool has_dist_lod, int dist_mask, bool dist_vis,
		bool is_lat_sub, bool smmi_vis, const PackedInt64Array &var_mmi_ids,
		const PackedInt32Array &var_extra_lat, int64_t p_epoch) {
	if (p_epoch != rec_epoch_) {
		rec_regs_.clear();
		mmi_params_.clear();
		rec_epoch_ = p_epoch;
	}
	mmi_params_.erase(uint64_t(mmi_id));
	if (smmi_id != 0) {
		mmi_params_.erase(uint64_t(smmi_id));
	}
	for (int64_t i = 0; i < var_mmi_ids.size(); ++i) {
		mmi_params_.erase(uint64_t(var_mmi_ids[i]));
	}
	RecReg r;
	r.mmi_id = uint64_t(mmi_id);
	r.smmi_id = uint64_t(smmi_id);
	r.band = band;
	r.variants = variants;
	r.active_now = active_now;
	r.is_loading = is_loading;
	r.has_dist_lod = has_dist_lod;
	r.dist_mask = dist_mask;
	r.dist_vis = dist_vis;
	r.is_lat_sub = is_lat_sub;
	r.smmi_vis = smmi_vis;
	const int64_t vn = std::min(var_mmi_ids.size(), var_extra_lat.size());
	r.var_mmi_ids.resize(size_t(vn));
	r.var_extra_lat.resize(size_t(vn));
	for (int64_t i = 0; i < vn; ++i) {
		r.var_mmi_ids[size_t(i)] = uint64_t(var_mmi_ids[i]);
		r.var_extra_lat[size_t(i)] = uint8_t(var_extra_lat[i] != 0 ? 1 : 0);
	}
	rec_regs_[key] = std::move(r);
}

void BeltItemsNative::unregister_records(int64_t key) {
	auto it = rec_regs_.find(key);
	if (it != rec_regs_.end()) {
		const RecReg &r = it->second;
		mmi_params_.erase(r.mmi_id);
		if (r.smmi_id != 0) {
			mmi_params_.erase(r.smmi_id);
		}
		for (uint64_t vid : r.var_mmi_ids) {
			mmi_params_.erase(vid);
		}
		rec_regs_.erase(it);
	}
}

int64_t BeltItemsNative::try_put_records(int64_t key, int base, int n, int cap, const AABB &bounds, int record_tex,
		bool active_now, int lod_band_mask, bool want_shadow, int64_t p_epoch, bool allow_fast_skip) {
	if (p_epoch != rec_epoch_) {
		rec_regs_.clear();
		mmi_params_.clear();
		rec_epoch_ = p_epoch;
		return -1;
	}
	auto it = rec_regs_.find(key);
	if (it == rec_regs_.end()) {
		return -1;
	}
	RecReg &r = it->second;
	if (r.is_loading || r.active_now != active_now || (r.smmi_id != 0) != want_shadow) {
		return -1;
	}
	if (r.has_dist_lod && r.dist_mask != lod_band_mask) {
		return -1;
	}
	MultiMeshInstance3D *mmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id(int64_t(r.mmi_id)));
	if (mmi == nullptr || mmi->get_multimesh().is_null()) {
		return -1;
	}
	if (r.smmi_id != 0 && (n > 0) != r.smmi_vis) {
		// Shadow proxy 0 <-> >0 visibility transitions check band / shadow radius in GDScript
		return -1;
	}
	if (r.has_dist_lod && !r.dist_vis && n > 0 && mmi->get_multimesh()->get_visible_instance_count() == 0) {
		// 0 -> >0 transition when registered with dist_vis=false (e.g. from an n==0 apply): recompute dist subset in GDScript
		return -1;
	}
	const bool mmi_vis = (n <= 0) ? false : (r.has_dist_lod ? r.dist_vis : !(r.is_lat_sub && !active_now));
	if (allow_fast_skip && param_dedup_ && r.last_synced && r.last_base == base && r.last_n == n && r.last_cap == cap &&
			r.last_tex == record_tex && r.last_bounds == bounds && r.last_lod_mask == lod_band_mask &&
			needs_identity_.count(r.mmi_id) == 0) {
		bool all_clean = true;
		Ref<MultiMesh> mm = mmi->get_multimesh();
		if (mm->get_instance_count() != cap || mm->get_visible_instance_count() != n ||
				mm->get_custom_aabb() != bounds || mmi->is_visible() != mmi_vis) {
			all_clean = false;
		}
		if (all_clean && r.smmi_id != 0) {
			if (needs_identity_.count(r.smmi_id) > 0) {
				all_clean = false;
			} else {
				MultiMeshInstance3D *smmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id(int64_t(r.smmi_id)));
				Ref<MultiMesh> smm = (smmi != nullptr) ? smmi->get_multimesh() : Ref<MultiMesh>();
				const bool smmi_vis = r.smmi_vis && n > 0;
				if (smm.is_null() || smm->get_instance_count() != cap || smm->get_visible_instance_count() != n ||
						smm->get_custom_aabb() != bounds || smmi->is_visible() != smmi_vis) {
					all_clean = false;
				}
			}
		}
		if (all_clean && r.variants > 1) {
			for (size_t vi = 0; vi < r.var_mmi_ids.size(); ++vi) {
				const uint64_t vid = r.var_mmi_ids[vi];
				if (needs_identity_.count(vid) > 0) {
					all_clean = false;
					break;
				}
				MultiMeshInstance3D *vm = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id(int64_t(vid)));
				Ref<MultiMesh> vmm = (vm != nullptr) ? vm->get_multimesh() : Ref<MultiMesh>();
				const bool vm_vis = (r.var_extra_lat[vi] != 0)
						? (active_now && n > 0 && (lod_band_mask & 1) != 0)
						: (active_now && n > 0);
				if (vmm.is_null() || vmm->get_instance_count() != cap || vmm->get_visible_instance_count() != n ||
						vmm->get_custom_aabb() != bounds || vm->is_visible() != vm_vis) {
					all_clean = false;
					break;
				}
			}
		}
		if (all_clean) {
			return 0;
		}
	}
	int64_t bytes = sync_records_mmi_ptr(mmi, base, n, cap, bounds, record_tex);
	if (!param_dedup_ || mmi->is_visible() != mmi_vis) {
		mmi->set_visible(mmi_vis);
	}
	if (r.smmi_id != 0) {
		MultiMeshInstance3D *smmi = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id(int64_t(r.smmi_id)));
		if (smmi == nullptr) {
			return -1;
		}
		bytes += sync_records_mmi_ptr(smmi, base, n, cap, bounds, record_tex);
		const bool smmi_vis = r.smmi_vis && n > 0;
		if (!param_dedup_ || smmi->is_visible() != smmi_vis) {
			smmi->set_visible(smmi_vis);
		}
	}
	if (r.variants > 1) {
		const int m_vars = active_now ? r.variants : 0;
		auto set_var_params = [&](MultiMeshInstance3D *obj, int vars_v, int var_v) {
			if (!param_dedup_) {
				obj->set_instance_shader_parameter(sn_belt_variants_, vars_v);
				obj->set_instance_shader_parameter(sn_belt_variant_, var_v);
				param_writes_ += 2;
				return;
			}
			MmiParamCache &pc = mmi_params_[uint64_t(obj->get_instance_id())];
			if (!pc.has_vars || pc.variants != vars_v) {
				obj->set_instance_shader_parameter(sn_belt_variants_, vars_v);
				pc.variants = vars_v;
				pc.has_vars = true;
				param_writes_++;
			}
			if (!pc.has_var || pc.variant != var_v) {
				obj->set_instance_shader_parameter(sn_belt_variant_, var_v);
				pc.variant = var_v;
				pc.has_var = true;
				param_writes_++;
			}
		};
		set_var_params(mmi, m_vars, 0);
		for (size_t vi = 0; vi < r.var_mmi_ids.size(); ++vi) {
			MultiMeshInstance3D *vm = Object::cast_to<MultiMeshInstance3D>(UtilityFunctions::instance_from_id(int64_t(r.var_mmi_ids[vi])));
			if (vm == nullptr) {
				return -1;
			}
			bytes += sync_records_mmi_ptr(vm, base, n, cap, bounds, record_tex);
			set_var_params(vm, r.variants, int(vi + 1));
			const bool vm_vis = (r.var_extra_lat[vi] != 0)
					? (active_now && n > 0 && (lod_band_mask & 1) != 0)
					: (active_now && n > 0);
			if (!param_dedup_ || vm->is_visible() != vm_vis) {
				vm->set_visible(vm_vis);
			}
		}
	}
	r.last_synced = true;
	r.last_base = base;
	r.last_n = n;
	r.last_cap = cap;
	r.last_tex = record_tex;
	r.last_lod_mask = lod_band_mask;
	r.last_bounds = bounds;
	if (!draw_kinds_.empty()) {
		mark_draw_kind_dirty(key);
	}
	return bytes;
}

Vector2 BeltItemsNative::calc_distance_thresholds(bool geom_lod_enabled, double scale, bool has_cam,
		bool is_ortho, double fov, double cam_size, double vp_h) {
	const float inf = std::numeric_limits<float>::infinity();
	if (!geom_lod_enabled) {
		return Vector2(inf, inf);
	}
	const double s = std::max(scale, 1e-6);
	if (!has_cam) {
		return Vector2(float(36.0 * s), float(72.0 * s));
	}
	const double lines = std::min(std::max(vp_h, 1.0), MAX_LOD_LINES);
	if (is_ortho) {
		const double px = lines / std::max(cam_size, 0.01);
		if (px >= LOD_DIST_PX_1 / s) {
			return Vector2(inf, inf);
		}
		if (px >= LOD_DIST_PX_2 / s) {
			return Vector2(0.0f, inf);
		}
		return Vector2(0.0f, 0.0f);
	}
	const double rad = std::clamp(fov, 5.0, 170.0) * 0.5 * (PI_VAL / 180.0);
	const double denom = 2.0 * std::tan(rad);
	const double px_to_dist = lines / std::max(denom, 0.01);
	const double d1 = std::clamp(px_to_dist / (LOD_DIST_PX_1 / s), LOD_D1_MIN, LOD_D1_MAX);
	const double d2 = std::clamp(px_to_dist / (LOD_DIST_PX_2 / s), d1 + LOD_D2_GAP, LOD_D2_MAX);
	return Vector2(float(d1), float(d2));
}

Vector2 BeltItemsNative::calc_character_thresholds(bool geom_lod_enabled, double scale) {
	const float inf = std::numeric_limits<float>::infinity();
	if (!geom_lod_enabled) {
		return Vector2(inf, inf);
	}
	const double s = std::max(scale, 1e-6);
	const double d1 = std::clamp(CHAR_LOD_D1 * s, LOD_D1_MIN, LOD_D1_MAX);
	const double d2 = std::clamp(CHAR_LOD_D2 * s, d1 + LOD_D2_GAP, LOD_D2_MAX);
	return Vector2(float(d1), float(d2));
}

Vector2 BeltItemsNative::calc_zoom_character_thresholds(bool geom_lod_enabled, double scale, bool zoom_mode,
		bool has_cam, bool is_ortho, double fov, double cam_size, double vp_h,
		const Vector3 &cam_pos, const Vector3 &anchor) {
	const Vector2 th = calc_character_thresholds(geom_lod_enabled, scale);
	if (!zoom_mode || !has_cam || !std::isfinite(anchor.x) || !std::isfinite(th.x) || !std::isfinite(th.y)) {
		return th;
	}
	const double s = std::max(scale, 1e-6);
	const double lines = std::min(std::max(vp_h, 1.0), MAX_LOD_LINES);
	if (is_ortho) {
		const double px = lines / std::max(cam_size, 0.01);
		if (px < LOD_DIST_PX_2 / s) {
			return Vector2(0.0f, 0.0f);
		}
		if (px < LOD_DIST_PX_1 / s) {
			return Vector2(0.0f, th.y);
		}
		return th;
	}
	const double cam_d = std::floor(double(cam_pos.distance_to(anchor)) / LOD_ZOOM_STEP) * LOD_ZOOM_STEP;
	const double rad = std::clamp(fov, 5.0, 170.0) * 0.5 * (PI_VAL / 180.0);
	const double px_to_dist = lines / std::max(2.0 * std::tan(rad), 0.01);
	const double c1 = px_to_dist / (LOD_DIST_PX_1 / s);
	const double c2 = px_to_dist / (LOD_DIST_PX_2 / s);
	const double r1 = std::sqrt(std::max(0.0, c1 * c1 - cam_d * cam_d));
	const double r2 = std::sqrt(std::max(0.0, c2 * c2 - cam_d * cam_d));
	double d1 = std::min(double(th.x), r1);
	double d2 = std::min(double(th.y), r2);
	if (d1 < 1.0) {
		d1 = 0.0;
	}
	if (d2 < 1.0) {
		d2 = 0.0;
	}
	return Vector2(float(d1), float(std::max(d2, d1)));
}

Vector2 BeltItemsNative::calc_lod_jitters(double d1, double d2, bool lod_blend) {
	if (!lod_blend) {
		return Vector2(0.0f, 0.0f);
	}
	double j1 = (std::isfinite(d1) && d1 > 0.0) ? std::min(d1 * LOD_JITTER_SHARE, LOD1_JITTER_MAX) : 0.0;
	double j2 = (std::isfinite(d2) && d2 > 0.0) ? std::min(d2 * LOD_JITTER_SHARE, LOD2_JITTER_MAX) : 0.0;
	if (std::isfinite(d1) && std::isfinite(d2) && d2 > d1) {
		const double cap = std::max(0.0, (d2 - d1) * 0.45);
		const double sum = j1 + j2;
		if (sum > cap && sum > 0.0) {
			const double scale = cap / sum;
			j1 *= scale;
			j2 *= scale;
		}
	}
	return Vector2(float(j1), float(j2));
}

int BeltItemsNative::calc_lod_mask(double d1, double d2, bool lod_blend, int forced_tier,
		const Vector3 &pos, const AABB &bounds, bool has_bounds) {
	if (forced_tier >= 0) {
		return 1 << std::clamp(forced_tier, 0, 2);
	}
	if (!std::isfinite(d1)) {
		return 1;
	}
	if (d2 <= 0.0) {
		return 4;
	}
	if (d1 <= 0.0) {
		return !std::isfinite(d2) ? 2 : 6;
	}
	if (std::isfinite(pos.x) && has_bounds) {
		const Vector3 bpos = bounds.position;
		const Vector3 bend = bounds.get_end();
		const Vector3 clamped(
				std::clamp(pos.x, bpos.x, bend.x),
				std::clamp(pos.y, bpos.y, bend.y),
				std::clamp(pos.z, bpos.z, bend.z));
		const double min_d = double(pos.distance_to(clamped));
		const Vector3 far_pt(
				std::abs(pos.x - bpos.x) > std::abs(pos.x - bend.x) ? bpos.x : bend.x,
				std::abs(pos.y - bpos.y) > std::abs(pos.y - bend.y) ? bpos.y : bend.y,
				std::abs(pos.z - bpos.z) > std::abs(pos.z - bend.z) ? bpos.z : bend.z);
		const double max_d = double(pos.distance_to(far_pt));
		const Vector2 jit_pad = calc_lod_jitters(d1, d2, lod_blend);
		const double pad = BAND_AABB_PAD + std::max(double(jit_pad.x), double(jit_pad.y));
		const double safe_min = std::max(0.0, min_d - pad);
		const double safe_max = max_d + pad;
		const bool b0 = safe_min < d1;
		const bool b1 = safe_min < d2 && safe_max >= d1;
		const bool b2 = std::isfinite(d2) && safe_max >= d2;
		int mask = (b0 ? 1 : 0) | (b1 ? 2 : 0) | (b2 ? 4 : 0);
		if (mask == 0) {
			mask = (safe_min >= d2) ? 4 : ((safe_min >= d1) ? 2 : 1);
		}
		return mask;
	}
	return 7;
}

void BeltItemsNative::register_dist_lod_mats(int64_t key, bool has_b2, bool same_01, bool b1_uses_pic,
		bool b2_is_proxy, const Array &b0_mats, const Array &b1_mats, const Array &b2_mats, int64_t p_epoch) {
	if (p_epoch != lod_epoch_) {
		dist_mats_.clear();
		split_mats_.clear();
		lod_epoch_ = p_epoch;
	}
	DistLodMatReg r;
	r.has_b2 = has_b2;
	r.same_01 = same_01;
	r.b1_uses_pic = b1_uses_pic;
	r.b2_is_proxy = b2_is_proxy;
	extract_mat_ids(b0_mats, r.b0_mats);
	extract_mat_ids(b1_mats, r.b1_mats);
	extract_mat_ids(b2_mats, r.b2_mats);
	dist_mats_[key] = std::move(r);
}

void BeltItemsNative::register_split_lod_mats(int64_t key, int band, bool same_01, bool b1_uses_pic,
		bool b2_is_proxy, const Array &mats, int64_t p_epoch) {
	if (p_epoch != lod_epoch_) {
		dist_mats_.clear();
		split_mats_.clear();
		lod_epoch_ = p_epoch;
	}
	SplitLodMatReg r;
	r.band = band;
	r.same_01 = same_01;
	r.b1_uses_pic = b1_uses_pic;
	r.b2_is_proxy = b2_is_proxy;
	extract_mat_ids(mats, r.mats);
	split_mats_[key] = std::move(r);
}

void BeltItemsNative::unregister_lod_mats(int64_t key) {
	dist_mats_.erase(key);
	split_mats_.erase(key);
}

void BeltItemsNative::clear_lod_mats() {
	dist_mats_.clear();
	split_mats_.clear();
}

void BeltItemsNative::apply_dist_mats_list(const std::vector<uint64_t> &ids, double min_sq, double max_sq,
		const Vector2 &jitter, double fade_start, double fade_end, bool with_fade) const {
	for (uint64_t id : ids) {
		ShaderMaterial *m = Object::cast_to<ShaderMaterial>(UtilityFunctions::instance_from_id(int64_t(id)));
		if (m == nullptr) {
			continue;
		}
		m->set_shader_parameter(sn_lod_min_sq_, float(min_sq));
		m->set_shader_parameter(sn_lod_max_sq_, float(max_sq));
		m->set_shader_parameter(sn_lod_jitter_, jitter);
		if (with_fade) {
			m->set_shader_parameter(sn_lod_fade_start_, float(fade_start));
			m->set_shader_parameter(sn_lod_fade_end_, float(fade_end));
		}
	}
}

void BeltItemsNative::apply_dist_entry(const std::vector<uint64_t> &b0, const std::vector<uint64_t> &b1,
		const std::vector<uint64_t> &b2, bool has_b2, bool same_01, bool b1_uses_pic, bool b2_is_proxy,
		double d1, double d2, double d1_sq, double d2_sq, bool lod_blend) const {
	const bool d1_on = std::isfinite(d1) && d1 > 0.0;
	const bool d2_on = has_b2 && std::isfinite(d2) && d2 > 0.0;
	const Vector2 jit = lod_blend ? calc_lod_jitters(d1, d2, true) : Vector2(0.0f, 0.0f);
	const double j1 = d1_on ? double(jit.x) : 0.0;
	const double j2 = d2_on ? double(jit.y) : 0.0;
	const bool b0_fade = lod_blend && ((!same_01 && d1_on) || (same_01 && d2_on));
	const double b0_end = b0_fade ? (same_01 ? d2 : d1) : 0.0;
	const double b0_start = b0_fade ? b0_end * (same_01 ? LOD1_FADE_RATIO : LOD0_FADE_RATIO) : 0.0;
	apply_dist_mats_list(b0, 0.0, same_01 ? (d2_on ? d2_sq : 0.0) : (d1_on ? d1_sq : 0.0),
			Vector2(0.0f, float(same_01 ? j2 : j1)), b0_start, b0_end, true);
	const bool b1_fade = lod_blend && d2_on && b1_uses_pic && b2_is_proxy;
	const double b1_end = b1_fade ? d2 : 0.0;
	const double b1_start = b1_fade ? b1_end * LOD1_FADE_RATIO : 0.0;
	apply_dist_mats_list(b1, d1_on ? d1_sq : 0.0, d2_on ? d2_sq : 0.0,
			Vector2(float(j1), float(j2)), b1_start, b1_end, true);
	apply_dist_mats_list(b2, d2_on ? d2_sq : 0.0, 0.0, Vector2(float(j2), 0.0f), 0.0, 0.0, false);
}

void BeltItemsNative::apply_split_entry(const std::vector<uint64_t> &mats, int band, bool same_01, bool b1_uses_pic,
		bool b2_is_proxy, double d1, double d2, bool lod_blend) const {
	const bool d1_on = std::isfinite(d1) && d1 > 0.0;
	const bool d2_on = std::isfinite(d2) && d2 > 0.0;
	double fstart = 0.0, fend = 0.0;
	if (band == 0) {
		if (lod_blend && d1_on && !same_01) {
			fend = d1;
			fstart = fend * LOD0_FADE_RATIO;
		}
	} else if (band == 1) {
		if (lod_blend && d2_on && b1_uses_pic && b2_is_proxy) {
			fend = d2;
			fstart = fend * LOD1_FADE_RATIO;
		}
	}
	apply_dist_mats_list(mats, 0.0, 0.0, Vector2(0.0f, 0.0f), fstart, fend, true);
}

void BeltItemsNative::sync_lod_uniforms(double d1, double d2, double d1_sq, double d2_sq,
		bool lod_blend, int64_t p_epoch) const {
	if (p_epoch != lod_epoch_) {
		return;
	}
	for (const auto &kv : dist_mats_) {
		const DistLodMatReg &r = kv.second;
		apply_dist_entry(r.b0_mats, r.b1_mats, r.b2_mats, r.has_b2, r.same_01, r.b1_uses_pic, r.b2_is_proxy,
				d1, d2, d1_sq, d2_sq, lod_blend);
	}
	for (const auto &kv : split_mats_) {
		const SplitLodMatReg &r = kv.second;
		apply_split_entry(r.mats, r.band, r.same_01, r.b1_uses_pic, r.b2_is_proxy, d1, d2, lod_blend);
	}
}

void BeltItemsNative::sync_dist_entry_uniforms_now(const Array &b0_mats, const Array &b1_mats,
		const Array &b2_mats, bool has_b2, bool same_01, bool b1_uses_pic, bool b2_is_proxy,
		double d1, double d2, double d1_sq, double d2_sq, bool lod_blend) const {
	std::vector<uint64_t> m0, m1, m2;
	extract_mat_ids(b0_mats, m0);
	extract_mat_ids(b1_mats, m1);
	extract_mat_ids(b2_mats, m2);
	apply_dist_entry(m0, m1, m2, has_b2, same_01, b1_uses_pic, b2_is_proxy, d1, d2, d1_sq, d2_sq, lod_blend);
}

void BeltItemsNative::sync_split_entry_uniforms_now(const Array &mats, int band, bool same_01,
		bool b1_uses_pic, bool b2_is_proxy, double d1, double d2, bool lod_blend) const {
	std::vector<uint64_t> ms;
	extract_mat_ids(mats, ms);
	apply_split_entry(ms, band, same_01, b1_uses_pic, b2_is_proxy, d1, d2, lod_blend);
}
