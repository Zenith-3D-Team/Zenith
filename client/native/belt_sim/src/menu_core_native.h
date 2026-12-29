#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Native helpers for P3 menu, settings, save/mod discovery, map-gen presets, core-split, and RCON.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstdint>

namespace godot {

class MenuCoreNative : public RefCounted {
	GDCLASS(MenuCoreNative, RefCounted)

protected:
	static void _bind_methods();

public:
	MenuCoreNative() = default;
	~MenuCoreNative() = default;

	// RCON framing & parsing
	PackedByteArray rcon_encode_packet(int32_t p_id, int32_t p_kind, const String &p_body) const;
	Dictionary rcon_try_pop_packet(const PackedByteArray &p_buffer) const;
	Dictionary rcon_parse_relay_header(const PackedByteArray &p_buffer) const;

	// Factorio config.ini parsing & mapping
	Dictionary factorio_parse_ini(const String &p_text) const;
	Dictionary factorio_values_from(const String &p_text) const;

	// Mod choices & dependency resolution
	Dictionary mod_parse_states(const String &p_zenith_mods_json, const String &p_mod_list_json) const;
	bool mod_newer_version(const String &p_a, const String &p_b) const;
	String mod_highest_version(const Array &p_versions) const;
	Array mod_parse_dependencies(const Array &p_deps) const;
	Dictionary mod_scan_folder_names(const PackedStringArray &p_files, const PackedStringArray &p_dirs,
			const Dictionary &p_dir_infos, const String &p_mods_dir) const;
	Dictionary mod_resolve_add_to(const Dictionary &p_running, const Array &p_wanted,
			const Dictionary &p_have, const Dictionary &p_infos) const;

	// Saves discovery & formatting
	String saves_clean_name(const String &p_name) const;
	String saves_when_text(int64_t p_unix_time, int64_t p_now_unix, int32_t p_bias_minutes) const;
	Array saves_sort_entries(const Array &p_folders, const Array &p_saves) const;
	Array saves_sort_list(const Array &p_saves) const;

	// Writing over a player's save (client/scripts/menu/save_files.gd). Both return "" or what the system said.
	// The new file takes the old one's name in one step: at any moment there is a whole file under it. (Godot's
	// DirAccess.rename deletes the old file first.)
	String file_replace(const String &p_from, const String &p_to) const;
	// What was written is on the disk, not only in the system's memory.
	String file_flush(const String &p_path) const;

	// Moving a player's save (client/scripts/menu/combine_saves.gd). A rename and nothing else: "there" when the new name is taken, in
	// the same step (looking first leaves a moment in which another program's file can get it, and would be lost), "drive" to another
	// drive or file system. (Godot's DirAccess.rename copies there, unflushed and uncompared, and deletes the old file.) Then nothing
	// is moved. "" once it is and the disk knows it, else what the system said.
	String file_move(const String &p_from, const String &p_to) const;
	// `p_to` gets the time `p_from` was last written.
	String file_times(const String &p_from, const String &p_to) const;
	// Which file or folder it is, whatever name or link leads there: "<drive>:<number>", "" when the system can't tell.
	String file_id(const String &p_path) const;
	// Whether only its name is on this disk, and its contents come from a cloud (OneDrive, iCloud) when somebody reads it.
	bool file_in_cloud(const String &p_path) const;

	// A folder `p_link` that shows `p_target`: a junction on Windows (needs no rights), a symlink elsewhere, made
	// without another program. "" or what the system said; then nothing is there. `p_link` must not exist.
	String link_make(const String &p_link, const String &p_target) const;

	// Map-gen presets & normalization
	Dictionary map_gen_strip_comments(const Dictionary &p_d) const;
	Dictionary map_gen_merged(const Dictionary &p_base, const Dictionary &p_over) const;
	int32_t map_gen_diff_count(const Variant &p_a, const Variant &p_b) const;
	Variant map_gen_get_value(const Dictionary &p_settings, const String &p_path, const Variant &p_fallback) const;
	void map_gen_set_value(const Dictionary &p_settings, const String &p_path, const Variant &p_value) const;
	Dictionary map_gen_normalize_stored(const Dictionary &p_base, const Variant &p_last) const;
	String map_gen_percent(double p_v) const;

	// Core split math
	Dictionary core_split_parse_classes(const String &p_text) const;
	Dictionary core_split_linux_classes(const Dictionary &p_freqs, double p_small_share) const;
	Dictionary core_split_mask(const Dictionary &p_classes, bool p_many) const;
	bool core_split_watch_step(const Dictionary &p_w, double p_now, bool p_ready, int64_t p_tick,
			double p_ups_floor, double p_ups_low_sec, double p_ups_grace_sec, double p_ups_window_sec) const;

	// Paths & settings math
	String paths_read_data_dir(const String &p_exe) const;
	String paths_absolute(const String &p_path, const String &p_repo_dir) const;
	bool paths_parse_config_path_cfg(const String &p_text) const;
	int32_t settings_worker_threads_cap(int32_t p_cores, const String &p_raw_arg) const;
	String settings_recommended_preset(int32_t p_cores, const String &p_adapter,
			double p_fps, double p_ups, const String &p_now) const;
	bool settings_recommended_merged_materials(const String &p_adapter, double p_frame_ms, double p_gpu_ms) const;
	int32_t settings_models_cap(const Variant &p_value, int32_t p_all_threshold) const;
	Vector2i settings_parse_resolution(const String &p_res) const;
	double settings_resolution_ratio(const String &p_res, const Vector2i &p_monitor) const;
	double settings_render_scale_for(double p_render_scale, double p_ratio) const;
	Array settings_resolution_choices(const Vector2i &p_monitor, bool p_full_screen, bool p_old_res,
			const Vector2i &p_default_size, const Array &p_resolutions, const String &p_current) const;
	Dictionary settings_followed(const String &p_was, const Vector2i &p_size, bool p_windowed,
			const Vector2i &p_default_size, bool p_has_stash) const;
	String settings_render_size_note(const Vector2i &p_output, const Vector2i &p_drawn, const String &p_who) const;

	// Front-end / Settings window / Model packs window pure helpers
	Array front_end_parse_address(const String &p_text) const;
	String settings_wrap_tooltip(const String &p_text, int32_t p_max_chars) const;
	String settings_format_numeric(double p_v, double p_step) const;
	double settings_parse_slider_input(const String &p_raw, double p_from, double p_to,
			double p_step, double p_display_scale, bool p_allow_all) const;
	String settings_slug(const String &p_text) const;
	Array packs_picker_variants(const String &p_fam, const Array &p_names) const;
	Array packs_connection_shapes(const String &p_fam, const Array &p_names) const;
	String packs_variant_label(const String &p_fam, const String &p_name) const;
	String packs_credit_line(const Dictionary &p_p) const;
	Array packs_filter_items(const Array &p_list, const String &p_filter) const;
	Array packs_filter_keys(const PackedStringArray &p_keys, const String &p_filter, bool p_icon_mode) const;
};

} // namespace godot
