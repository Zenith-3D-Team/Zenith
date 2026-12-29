#pragma once
// BeltItemsNative: the steady-state fast path of ItemCards.put_mv (scripts/world/item_cards.gd).
// BeltMvNative already fills the MultiMesh buffers; what ran in GDScript each frame was the per-kind
// bookkeeping around handing one over (dictionary reads, state arrays, visibility checks). For a kind
// whose state did not change since the GDScript path last set it up, try_put() does just what that
// path ends with (RenderingServer.multimesh_set_buffer, visible count) and says so; any change
// (hidden, loading, new cap/bounds/band mask, variants epoch) returns 0 and GDScript runs as before.
// GPL-3.0.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

class MultiMeshInstance3D;

class BeltItemsNative : public RefCounted {
	GDCLASS(BeltItemsNative, RefCounted)

	struct Reg {
		uint64_t object_id = 0; // the kind's primary MultiMeshInstance3D
		std::vector<uint64_t> extra_object_ids; // active variant MultiMeshInstance3Ds (v >= 1)
		uint64_t smmi_id = 0; // optional shadow proxy MultiMeshInstance3D
		bool has_sent_buf = false;
		uint32_t last_buf_hash = 0;
		bool has_buf_hash = false;
		int cap = 0;
		int mask = 0;
		bool nonzero = false;
		AABB bounds;
	};
	struct DrawKindReg {
		uint64_t mmi_id = 0;
		Vector3 lift;
		PackedFloat32Array buf;
		int last_vis = -1;
		uint64_t last_seen_gen = 0;
	};
	struct RecReg {
		uint64_t mmi_id = 0;
		uint64_t smmi_id = 0;
		int band = 0;
		int variants = 0;
		bool active_now = false;
		bool is_loading = false;
		bool has_dist_lod = false;
		int dist_mask = 0;
		bool dist_vis = false;
		bool is_lat_sub = false;
		bool smmi_vis = false;
		bool last_synced = false;
		int last_base = 0;
		int last_n = -1;
		int last_cap = -1;
		int last_tex = -1;
		int last_lod_mask = -1;
		AABB last_bounds;
		std::vector<uint64_t> var_mmi_ids;
		std::vector<uint8_t> var_extra_lat;
	};
	struct DistLodMatReg {
		bool has_b2 = false;
		bool same_01 = false;
		bool b1_uses_pic = false;
		bool b2_is_proxy = false;
		std::vector<uint64_t> b0_mats;
		std::vector<uint64_t> b1_mats;
		std::vector<uint64_t> b2_mats;
	};
	struct SplitLodMatReg {
		int band = 0;
		bool same_01 = false;
		bool b1_uses_pic = false;
		bool b2_is_proxy = false;
		std::vector<uint64_t> mats;
	};
	std::unordered_map<int64_t, Reg> regs;
	std::unordered_map<int64_t, DrawKindReg> draw_kinds_;
	std::unordered_map<int64_t, RecReg> rec_regs_;
	std::unordered_map<int, PackedFloat32Array> id_bufs_;
	std::unordered_set<uint64_t> needs_identity_;
	std::unordered_map<int64_t, DistLodMatReg> dist_mats_;
	std::unordered_map<int64_t, SplitLodMatReg> split_mats_;
	struct MmiParamCache {
		int base = 0;
		int tex = 0;
		int variants = 0;
		int variant = 0;
		bool has_base = false;
		bool has_tex = false;
		bool has_vars = false;
		bool has_var = false;
	};
	std::unordered_map<uint64_t, MmiParamCache> mmi_params_;
	bool param_dedup_ = true;
	int64_t param_writes_ = 0;
	int64_t mv_hash_passes_ = 0;
	int64_t epoch = 0;
	int64_t draw_epoch_ = -1;
	uint64_t draw_gen_ = 0;
	int64_t rec_epoch_ = 0;
	int64_t lod_epoch_ = 0;

	StringName sn_belt_base_;
	StringName sn_belt_tex_;
	StringName sn_belt_variants_;
	StringName sn_belt_variant_;
	StringName sn_lod_min_sq_;
	StringName sn_lod_max_sq_;
	StringName sn_lod_jitter_;
	StringName sn_lod_fade_start_;
	StringName sn_lod_fade_end_;

	int64_t sync_records_mmi_ptr(MultiMeshInstance3D *mmi, int base, int n, int cap, const AABB &bounds, int record_tex);
	void apply_dist_mats_list(const std::vector<uint64_t> &ids, double min_sq, double max_sq,
			const Vector2 &jitter, double fade_start, double fade_end, bool with_fade) const;
	void apply_dist_entry(const std::vector<uint64_t> &b0, const std::vector<uint64_t> &b1,
			const std::vector<uint64_t> &b2, bool has_b2, bool same_01, bool b1_uses_pic, bool b2_is_proxy,
			double d1, double d2, double d1_sq, double d2_sq, bool lod_blend) const;
	void apply_split_entry(const std::vector<uint64_t> &mats, int band, bool same_01, bool b1_uses_pic,
			bool b2_is_proxy, double d1, double d2, bool lod_blend) const;

protected:
	static void _bind_methods();

public:
	BeltItemsNative();

	// Remembers a kind the GDScript path just brought to its steady state.
	void register_kind(int64_t key, int64_t object_id, int cap, int mask, bool nonzero, const AABB &bounds, int64_t p_epoch);
	void register_kind_variants(int64_t key, int64_t object_id, const PackedInt64Array &extra_ids, int cap, int mask, bool nonzero, const AABB &bounds, int64_t p_epoch);
	void register_kind_full(int64_t key, int64_t object_id, const PackedInt64Array &extra_ids, int64_t smmi_id,
			bool has_sent_buf, int64_t last_buf_hash, bool has_buf_hash, int cap, int mask, bool nonzero,
			const AABB &bounds, int64_t p_epoch);
	void unregister_kind(int64_t key);
	void clear();
	// 0: not handled (run the GDScript path); 1: handled; >=2: handled and buffer uploaded (1 + uploaded MMI count).
	int try_put(int64_t key, const PackedFloat32Array &buf, int visible_count, int cap, const AABB &bounds, int mask, int64_t p_epoch);
	int try_put_mv(int64_t key, const PackedFloat32Array &buf, int visible_count, int cap, const AABB &bounds, int mask,
			int changed, bool mv_skip_clean, bool has_shadow_proxy, bool shadow_vis_ok, int64_t p_epoch);
	int64_t get_mv_hash_passes() const { return mv_hash_passes_; }
	void reset_mv_hash_passes() { mv_hash_passes_ = 0; }
	int64_t get_mv_last_hash(int64_t key) const;
	PackedFloat32Array pack_draw_batch(const PackedVector3Array &positions, const PackedFloat32Array &yaws, const Vector3 &lift, const PackedFloat32Array &buf) const;
	PackedFloat32Array pack_draw_arrays(const Array &positions, const Array &yaws, const Vector3 &lift, const PackedFloat32Array &buf) const;
	int registered_count() const { return (int)regs.size(); }

	// Direct C++ ItemCards.draw() / draw_flat() steady path (--native-main-trim)
	void sync_draw_epoch(int64_t p_epoch);
	void register_draw_kind(int64_t key, int64_t mmi_id, const Vector3 &lift, int64_t p_epoch);
	void set_draw_kind_lift(int64_t key, const Vector3 &lift);
	void mark_draw_kind_dirty(int64_t key);
	void unregister_draw_kind(int64_t key);
	Array draw_groups(const Dictionary &groups, const Dictionary &yaws, int64_t p_epoch);
	Array draw_packed_flat(const PackedInt64Array &keys, const PackedInt32Array &counts,
			const PackedVector3Array &positions, const PackedFloat32Array &yaws, int64_t p_epoch);
	void export_draw_buffers(Dictionary dst) const;

	// Identity buffer & records path (put_records / _sync_records_mmi)
	PackedFloat32Array identity_buf(int cap);
	int64_t sync_records_mmi(Object *mmi_obj, int base, int n, int cap, const AABB &bounds, int record_tex);
	void mark_needs_identity(int64_t mmi_id);
	void clear_needs_identity(int64_t mmi_id);
	bool has_needs_identity(int64_t mmi_id) const;
	void clear_identity_tracking();
	void invalidate_records_sync();
	void set_param_dedup(bool on);
	bool get_param_dedup() const { return param_dedup_; }
	int64_t get_param_writes() const { return param_writes_; }
	void reset_param_writes() { param_writes_ = 0; }

	void register_records(int64_t key, int64_t mmi_id, int64_t smmi_id, int band, int variants, bool active_now,
			bool is_loading, bool has_dist_lod, int dist_mask, bool dist_vis, bool is_lat_sub, bool smmi_vis,
			const PackedInt64Array &var_mmi_ids, const PackedInt32Array &var_extra_lat, int64_t p_epoch);
	void unregister_records(int64_t key);
	int64_t try_put_records(int64_t key, int base, int n, int cap, const AABB &bounds, int record_tex,
			bool active_now, int lod_band_mask, bool want_shadow, int64_t p_epoch, bool allow_fast_skip = true);

	// Distance-LOD uniform math & material sync
	static Vector2 calc_distance_thresholds(bool geom_lod_enabled, double scale, bool has_cam, bool is_ortho,
			double fov, double cam_size, double vp_h);
	static Vector2 calc_character_thresholds(bool geom_lod_enabled, double scale);
	static Vector2 calc_zoom_character_thresholds(bool geom_lod_enabled, double scale, bool zoom_mode, bool has_cam,
			bool is_ortho, double fov, double cam_size, double vp_h, const Vector3 &cam_pos, const Vector3 &anchor);
	static Vector2 calc_lod_jitters(double d1, double d2, bool lod_blend);
	static int calc_lod_mask(double d1, double d2, bool lod_blend, int forced_tier, const Vector3 &pos,
			const AABB &bounds, bool has_bounds);

	void register_dist_lod_mats(int64_t key, bool has_b2, bool same_01, bool b1_uses_pic, bool b2_is_proxy,
			const Array &b0_mats, const Array &b1_mats, const Array &b2_mats, int64_t p_epoch);
	void register_split_lod_mats(int64_t key, int band, bool same_01, bool b1_uses_pic, bool b2_is_proxy,
			const Array &mats, int64_t p_epoch);
	void unregister_lod_mats(int64_t key);
	void clear_lod_mats();
	void sync_lod_uniforms(double d1, double d2, double d1_sq, double d2_sq, bool lod_blend, int64_t p_epoch) const;
	void sync_dist_entry_uniforms_now(const Array &b0_mats, const Array &b1_mats, const Array &b2_mats,
			bool has_b2, bool same_01, bool b1_uses_pic, bool b2_is_proxy,
			double d1, double d2, double d1_sq, double d2_sq, bool lod_blend) const;
	void sync_split_entry_uniforms_now(const Array &mats, int band, bool same_01, bool b1_uses_pic,
			bool b2_is_proxy, double d1, double d2, bool lod_blend) const;
};

} // namespace godot
