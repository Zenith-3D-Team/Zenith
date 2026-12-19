#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native port of P3 world asset, pipeline, look, and utility logic.

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <string>

namespace godot {

class WorldAssetsNative : public RefCounted {
	GDCLASS(WorldAssetsNative, RefCounted)

	mutable std::mutex tables_mutex_;
	std::unordered_set<std::string> numbered_protos_;
	std::unordered_set<std::string> known_names_;

	static std::string to_utf8(const String &p_str);
	static std::string to_lower_ascii_or_utf8(const String &p_str);
	static int safe_int(double p_v);
	static String canonical_pack_id(const String &p_id);
	bool is_numbered_proto_utf8(const std::string &p_s) const;

protected:
	static void _bind_methods();

public:
	WorldAssetsNative() = default;
	~WorldAssetsNative() = default;

	// --- ModelPacks ---
	void set_pack_tables(const Dictionary &p_numbered_protos, const Dictionary &p_known_names);
	void set_known_names(const Dictionary &p_known_names);
	String variant_base(const String &p_name) const;
	Array variants_in(const Dictionary &p_names, const String &p_name, bool p_gaps = false) const;
	String alias_name(const String &p_name, const Dictionary &p_aliases) const;
	Dictionary aliased_map(const Dictionary &p_names, const Dictionary &p_aliases) const;
	String pack_family(const String &p_name) const;
	Array ordered_packs(const Array &p_found, const Array &p_order, const Array &p_off) const;
	bool pack_provides(const Dictionary &p_models, const String &p_name) const;

	// --- ItemModels ---
	Array compact_lod_arrays(const Array &p_arrays, const PackedInt32Array &p_idx) const;
	Array weld_for_lod(const Array &p_arrays, const PackedColorArray &p_cols_override, bool p_split_normals = true) const;
	PackedColorArray bake_uv_colors(const Array &p_arrays, const Ref<Image> &p_img, const Color &p_mean) const;

	// --- Looks ---
	Variant looks_from_json(const Variant &p_v) const;
	Variant blend_look_row(const Array &p_row, double p_t, bool p_morning) const;
	Array env_halves(const Color &p_amb_color, double p_amb_energy, const Color &p_sun_lin, const Vector3 &p_to_sun, const Dictionary &p_look) const;

	// --- PipeInsides ---
	bool pipe_insides_wanted(const String &p_file_name, bool p_enabled) const;
	int pipe_insides_add(Array p_arrays, const AABB &p_glass_box = AABB()) const;

	// --- PipeCovers ---
	Array pipe_cover_ports(const Variant &p_fb, const String &p_type, int p_fa) const;
	Array pipe_cover_places(const Array &p_port_list, int p_covers, const Transform3D &p_base) const;
	Array pipe_cover_extract_cap(const Array &p_ending_surfaces, const Array &p_straight_surfaces, bool p_ending_doubled_hint, bool p_flush_edge, double p_cap_edge_z) const;

	// --- DecorSheetBaker ---
	Dictionary decor_bgra_to_rgba_and_check(const PackedByteArray &p_bytes, int p_width, int p_height, bool p_swap_bgra) const;

	// --- UpsGovernor ---
	Array governor_order(bool p_last, bool p_v2, bool p_fullsim) const;
	double governor_limit_with(const String &p_knob, double p_now, double p_value) const;
	double governor_measure_ups(const Array &p_samples, double p_clock, double p_window, bool p_governor_v2) const;

	// --- Predicted ---
	Dictionary predicted_unpaid_counts(const PackedStringArray &p_items) const;
	int predicted_find_spend_idx(const PackedVector2Array &p_positions, const PackedInt32Array &p_proto_ids, const PackedByteArray &p_built_flags, int p_proto_id, const Vector2 &p_pos) const;
	PackedInt32Array predicted_prune_spends(const PackedInt32Array &p_ticks, const PackedInt32Array &p_msecs, const PackedByteArray &p_built_flags, int p_server_tick, int p_now_msec, int p_refused_ticks, int p_refused_msec, int p_give_up_msec) const;

	// --- UndergroundPairs ---
	Vector2 underground_dir_vec(int p_dir) const;
	Dictionary underground_tunnel_mark(const Vector2 &p_at, const Vector2 &p_flow, const Color &p_colour, bool p_arrow = true) const;
	Dictionary underground_removed_mark(const Vector2 &p_at, const Vector2 &p_flow, const Color &p_colour, const Color &p_arrow_colour, bool p_arrow = true) const;
	int underground_pipe_across_mask(const Vector2 &p_way) const;
	bool underground_side_load_matches(const String &p_type, const Vector2 &p_n_pos, int p_n_dir, const String &p_extra_u, const Vector2 &p_at) const;

	// --- VisualTurns ---
	bool visual_turn_eligible(const String &p_proto_type, const Vector2i &p_tile_size, const Dictionary &p_x) const;
	int visual_turn_claim_idx(const Array &p_entries, int p_proto_id, const Vector2 &p_pos, int p_now_msec, int p_max_age_msec) const;
	Array visual_turn_drop_stale(const Array &p_entries, int p_now_msec, int p_max_age_msec) const;
};

} // namespace godot
