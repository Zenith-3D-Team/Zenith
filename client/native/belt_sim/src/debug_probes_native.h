#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// DebugProbesNative: pure telemetry, ring-buffer/percentile/spike classification,
// stutter/soak summary aggregation, LOD dump formatting, update overlay math/buffers,
// render stage classification, and debug menu pure logic.

#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <cstdint>
#include <vector>

namespace godot {

class DebugProbesNative : public RefCounted {
	GDCLASS(DebugProbesNative, RefCounted)

public:
	static constexpr int DEFAULT_RING_FRAMES = 300;
	static constexpr double SPIKE_DEFAULT_MS = 33.0;

	DebugProbesNative();

	// --- Ring buffer, histogram, percentiles, spike classification ---
	void ring_reset(int p_capacity = DEFAULT_RING_FRAMES);
	void ring_push(double p_ms);
	int ring_size() const { return ring_cap_; }
	int ring_at() const { return ring_at_; }
	Dictionary ring_plot_data(double p_width, double p_height, double p_scale_ms) const;
	PackedInt32Array ring_histogram(const PackedFloat64Array &p_edges_ms) const;
	int classify_frame_spike(double p_ms) const;

	double pct(const Array &p_values, double p_q) const;
	double pct_floor(const PackedFloat64Array &p_values, double p_q) const;
	Array sort_top_counts(const Dictionary &p_counts, int p_limit) const;

	// --- DebugOverlay ---
	String format_big(int64_t p_n) const;
	String addon_id_of(const String &p_node_name) const;
	double spike_arg_ms(const PackedStringArray &p_args, double p_default_ms = SPIKE_DEFAULT_MS) const;
	String spike_arg_path(const PackedStringArray &p_args, const String &p_default_path = "user://debug/spikes.log") const;
	String spike_header(bool p_threaded, bool p_has_rd) const;
	Array spike_split(int64_t p_end, int64_t p_deferred, int64_t p_pre, int64_t p_post, int64_t p_now, bool p_threaded = false) const;
	String spike_cam_text(const String &p_mode, double p_speed, bool p_cut, int64_t p_pipelines, double p_cpu_ms, double p_wall_ms) const;
	String spike_render_part(const Dictionary &p_rs, const Array &p_stages) const;
	Dictionary spike_deltas(const Dictionary &p_a, const Dictionary &p_b) const;
	String spike_line(int64_t p_frame_us, int64_t p_scripts_us, const Array &p_split, const Dictionary &p_scripts,
			const Dictionary &p_deltas, int64_t p_nodes, double p_at_s, bool p_threaded,
			const String &p_render, const String &p_cam, const Array &p_slowest_msg) const;
	String top_scripts_line(const Dictionary &p_proc_ema) const;
	Dictionary proc_end_frame(const Dictionary &p_proc_frame, Dictionary p_proc_ema, double p_total_ms,
			bool p_has_sample, double p_peak_ms, double p_peak_cur, int64_t p_peak_at, int64_t p_now_usec) const;

	// --- RenderStats ---
	String render_stage_of(const String &p_step) const;
	Array render_stages(const Dictionary &p_gpu, const Dictionary &p_cpu) const;
	Array fold_render_steps(const Array &p_raw_steps) const;

	// --- StutterProbe ---
	String digitless(const String &p_name) const;
	Dictionary summarize_frames(const Array &p_frames) const;
	PackedStringArray format_windows(const Array &p_frames) const;
	PackedStringArray format_seconds(const Array &p_frames) const;
	Dictionary step_medians(const Array &p_frames) const;
	Dictionary segments_from_marks(const Array &p_marks_at_label, int64_t p_start_at, double p_min_ms, bool p_deep) const;
	Dictionary fly_step_pose(int p_code, double p_f, double p_delta, double p_fly_speed,
			const Vector3 &p_eye, const Vector3 &p_from, const Vector3 &p_blend_from,
			double p_yaw, double p_yaw_from) const;
	Dictionary compute_latency_stats(const Array &p_lat, const Array &p_load_frames, const Array &p_walk_frames) const;

	// --- SoakProbe ---
	void soak_reset();
	void soak_push_frame(double p_frame_ms, double p_process_ms);
	Dictionary soak_build_sample(const Dictionary &p_snapshot);
	Dictionary soak_summarize(const Array &p_samples, double p_elapsed_sec,
			int64_t p_builds, int64_t p_builds_seen, int64_t p_mines_seen, double p_sample_interval) const;

	// --- LodDump ---
	double lod_chunk_allowed(const Vector2i &p_c, const Vector3 &p_camera, double p_per_tile,
			double p_flat, int p_chunk_size, double p_lod_height) const;
	Array lod_collect_chunks(const Array &p_keys, const Vector2i &p_focus_chunk,
			const Vector2i &p_cam_chunk, int p_radius) const;
	String lod_key_label(const Variant &p_key, const Dictionary &p_mesh_names) const;
	PackedStringArray lod_node_anomalies(bool p_is_flat_belt, bool p_is_belt_part, bool p_far_far,
			bool p_mmi_visible, bool p_has_fade, double p_fade_val, bool p_rs_fade_mismatch,
			bool p_stuck_fade, bool p_zero_inst, bool p_null_mesh, bool p_empty_surf,
			bool p_mesh_mismatch, bool p_bad_xform, bool p_aabb_finite, bool p_far_hides) const;
	String lod_format_protos(const Dictionary &p_proto_counts) const;
	Dictionary lod_format_summary(const String &p_out_path, bool p_ok, int p_chunks_count, const Vector2i &p_focus_chunk,
			const Vector2i &p_cam_chunk, double p_lod_threshold, double p_lod_bias, double p_distance_scale,
			int64_t p_level_gen, int64_t p_gen, const Array &p_anomaly_lines, const Array &p_watch_lines,
			const String &p_text) const;

	// --- UpdateOverlay ---
	int update_guess_dir(const Vector2i &p_tile_size, const Vector2 &p_pos) const;
	Vector2 update_lane_point(const Array &p_g, int p_pos) const;
	Array update_geo_of_meta(const PackedInt32Array &p_m) const;
	Array update_lattice_against_sim(const PackedInt64Array &p_keys, const PackedInt32Array &p_lattice_v,
			const PackedInt32Array &p_fronts) const;
	PackedFloat32Array update_append_still(PackedFloat32Array p_out, const Vector2 &p_c, const Vector2 &p_size,
			double p_angle, double p_line, const Color &p_col, double p_born) const;
	PackedFloat32Array update_append_still_lane(PackedFloat32Array p_out, const Array &p_g, const Color &p_col,
			double p_born, double p_width) const;
	PackedFloat32Array update_build_still_buffer(const PackedFloat32Array &p_out, double p_lift) const;
	Dictionary update_drain_layer(const Ref<MultiMesh> &p_mm, const PackedFloat32Array &p_queue,
			PackedFloat32Array p_mirror, int p_used, int p_next, double p_t, double p_lift,
			int p_cap, int p_writes_per_frame) const;
	String update_legend_line(const String &p_id, const String &p_part, const Dictionary &p_stats,
			const Dictionary &p_counts, const Dictionary &p_lane_names, double p_held_sec,
			const String &p_kind_name, int64_t p_rate) const;

	// --- DebugMenu ---
	String clock_text(double p_daytime) const;
	double slider_of(double p_daytime) const;
	double daytime_of(double p_slider) const;
	String menu_num_str(double p_v) const;
	String fs_fmt(double p_v) const;
	String report_value(const Dictionary &p_r, const String &p_key) const;
	String report_change(const Dictionary &p_r, const Dictionary &p_prev, const String &p_key) const;
	int report_better(const Dictionary &p_r, const Dictionary &p_prev, const String &p_key, bool p_lower_better) const;
	String setup_text(const Dictionary &p_report) const;
	String report_text(const Dictionary &p_report, const Array &p_report_rows) const;
	String light_text(const Array &p_light_defs, const Dictionary &p_pbr_tune, const Array &p_live_toggles,
			const Array &p_live_defs, const Dictionary &p_live_vals) const;
	String light_slider_label(double p_v, double p_default_v, bool p_has_override) const;
	String live_slider_label(double p_v, double p_was_v, bool p_has_override) const;
	Dictionary parse_teleport_coords(const String &p_x, const String &p_y) const;
	String format_scene_audit(const Dictionary &p_counts) const;
	String format_snapshot(const Dictionary &p_data) const;

protected:
	static void _bind_methods();

private:
	std::vector<double> ring_;
	int ring_cap_ = DEFAULT_RING_FRAMES;
	int ring_at_ = 0;

	std::vector<double> soak_frames_;
	std::vector<double> soak_process_ms_;
};

} // namespace godot
