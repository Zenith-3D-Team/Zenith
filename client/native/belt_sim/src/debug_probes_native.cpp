// SPDX-License-Identifier: GPL-3.0-or-later
#include "debug_probes_native.h"

#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/transform3d.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <unordered_map>
#include <utility>

using namespace godot;

namespace {

constexpr double kPi = 3.14159265358979323846;

inline double finite_or(double v, double fallback = 0.0) {
	return std::isfinite(v) ? v : fallback;
}

inline double snap_val(double v, double step) {
	if (!std::isfinite(v) || step <= 0.0) {
		return 0.0;
	}
	return std::floor(v / step + 0.5) * step;
}

inline double fposmod_safe(double a, double b) {
	if (!std::isfinite(a) || !std::isfinite(b) || b == 0.0) {
		return 0.0;
	}
	double r = std::fmod(a, b);
	if ((r > 0.0 && b < 0.0) || (r < 0.0 && b > 0.0)) {
		r += b;
	}
	if (r == 0.0) {
		return 0.0;
	}
	return r;
}

inline double clamp_d(double v, double lo, double hi) {
	if (!std::isfinite(v)) {
		return lo;
	}
	return v < lo ? lo : (v > hi ? hi : v);
}

inline int clamp_i(int v, int lo, int hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

double pct_ceil_vec(std::vector<double> &vals, double q) {
	if (vals.empty()) {
		return 0.0;
	}
	std::sort(vals.begin(), vals.end());
	int n = static_cast<int>(vals.size());
	int idx = clamp_i(static_cast<int>(std::ceil(q * static_cast<double>(n))) - 1, 0, n - 1);
	return vals[static_cast<size_t>(idx)];
}

double pct_floor_vec(std::vector<double> &vals, double q) {
	if (vals.empty()) {
		return 0.0;
	}
	std::sort(vals.begin(), vals.end());
	int n = static_cast<int>(vals.size());
	int idx = std::min(n - 1, std::max(0, static_cast<int>(static_cast<double>(n) * q)));
	return vals[static_cast<size_t>(idx)];
}

String fmt_fixed(double v, int decimals) {
	if (!std::isfinite(v)) {
		v = 0.0;
	}
	int d = decimals < 0 ? 0 : (decimals > 9 ? 9 : decimals);
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%.*f", d, v);
	return String::utf8(buf);
}

String fmt_big_int(int64_t n) {
	if (n >= 1000000) {
		return fmt_fixed(static_cast<double>(n) / 1000000.0, 2) + " M";
	}
	if (n >= 1000) {
		return fmt_fixed(static_cast<double>(n) / 1000.0, 1) + " k";
	}
	return String::num_int64(n);
}

String fmt_signed_pct(double pct_val) {
	if (!std::isfinite(pct_val)) {
		return "same";
	}
	String s = fmt_fixed(std::fabs(pct_val), 1);
	return (pct_val >= 0.0 ? "+" : "-") + s + "%";
}

bool is_second_part_key(const String &k) {
	if (k.begins_with("w_")) {
		return true;
	}
	return k == "flush" || k == "draw" || k == "pre_process" || k == "after_process" ||
			k == "ap_deferred" || k == "ap_delete_timers_draw" || k == "ap_physics";
}

String stage_of_step(const String &step) {
	String s = step.to_lower();
	if (s.contains("shadow")) {
		return "shadows";
	}
	if (s.contains("pre-pass") || s.contains("depth pre")) {
		return "pre-pass";
	}
	if (s.contains("opaque pass")) {
		return "opaque";
	}
	if (s.contains("motion")) {
		return "motion";
	}
	if (s.contains("transparent pass")) {
		return "transparent";
	}
	static const char *const kPostWords[] = {
		"tonemap", "fsr", "taa", "resolve", "copy", "merge specular",
		"sub-surface", "post transparent", "upscal", "dlss", "glow",
		"dof", "luminance", "screen space",
	};
	for (const char *w : kPostWords) {
		if (s.contains(w)) {
			return "post";
		}
	}
	return "rest";
}

} // namespace

DebugProbesNative::DebugProbesNative() {
	ring_.assign(DEFAULT_RING_FRAMES, 0.0);
}

void DebugProbesNative::ring_reset(int p_capacity) {
	ring_cap_ = clamp_i(p_capacity, 1, 65536);
	ring_.assign(static_cast<size_t>(ring_cap_), 0.0);
	ring_at_ = 0;
}

void DebugProbesNative::ring_push(double p_ms) {
	if (ring_cap_ <= 0 || ring_.empty()) {
		ring_reset(DEFAULT_RING_FRAMES);
	}
	double v = std::isfinite(p_ms) ? p_ms : 0.0;
	int idx = clamp_i(ring_at_, 0, ring_cap_ - 1);
	ring_[static_cast<size_t>(idx)] = v;
	ring_at_ = (idx + 1) % ring_cap_;
}

Dictionary DebugProbesNative::ring_plot_data(double p_width, double p_height, double p_scale_ms) const {
	Dictionary out;
	PackedVector2Array points;
	std::vector<double> sorted;
	if (ring_cap_ <= 0 || ring_.empty() || !std::isfinite(p_width) || !std::isfinite(p_height) ||
			!std::isfinite(p_scale_ms) || p_scale_ms <= 0.0) {
		out["points"] = points;
		out["p50"] = 0.0;
		out["p99"] = 0.0;
		out["worst"] = 0.0;
		out["has_data"] = false;
		out["text"] = "";
		return out;
	}
	sorted.reserve(static_cast<size_t>(ring_cap_));
	double denom = static_cast<double>(std::max(1, ring_cap_ - 1));
	for (int i = 0; i < ring_cap_; ++i) {
		int idx = (ring_at_ + i) % ring_cap_;
		double ms = ring_[static_cast<size_t>(idx)];
		if (!std::isfinite(ms) || ms <= 0.0) {
			continue;
		}
		sorted.push_back(ms);
		double x = p_width * static_cast<double>(i) / denom;
		double y = p_height * (1.0 - std::min(ms, p_scale_ms) / p_scale_ms);
		points.push_back(Vector2(static_cast<real_t>(x), static_cast<real_t>(y)));
	}
	out["points"] = points;
	if (sorted.empty()) {
		out["p50"] = 0.0;
		out["p99"] = 0.0;
		out["worst"] = 0.0;
		out["has_data"] = false;
		out["text"] = "";
		return out;
	}
	std::sort(sorted.begin(), sorted.end());
	int n = static_cast<int>(sorted.size());
	double p50 = sorted[static_cast<size_t>(n / 2)];
	double p99 = sorted[static_cast<size_t>(std::min(n - 1, static_cast<int>(static_cast<double>(n) * 0.99)))];
	double worst = sorted[static_cast<size_t>(n - 1)];
	out["p50"] = p50;
	out["p99"] = p99;
	out["worst"] = worst;
	out["has_data"] = true;
	out["text"] = String("frame p50 ") + fmt_fixed(p50, 1) + "  p99 " + fmt_fixed(p99, 1) +
			"  worst " + fmt_fixed(worst, 1) + " ms";
	return out;
}

PackedInt32Array DebugProbesNative::ring_histogram(const PackedFloat64Array &p_edges_ms) const {
	int ec = static_cast<int>(p_edges_ms.size());
	PackedInt32Array bins;
	bins.resize(ec + 1);
	int32_t *bptr = bins.ptrw();
	std::memset(bptr, 0, static_cast<size_t>(ec + 1) * sizeof(int32_t));
	if (ring_.empty()) {
		return bins;
	}
	const double *eptr = p_edges_ms.ptr();
	for (int i = 0; i < ring_cap_; ++i) {
		double ms = ring_[static_cast<size_t>(i)];
		if (!std::isfinite(ms) || ms <= 0.0) {
			continue;
		}
		int bin = ec;
		for (int j = 0; j < ec; ++j) {
			double edge = finite_or(eptr[j], 0.0);
			if (ms <= edge) {
				bin = j;
				break;
			}
		}
		bin = clamp_i(bin, 0, ec);
		bptr[bin] += 1;
	}
	return bins;
}

int DebugProbesNative::classify_frame_spike(double p_ms) const {
	if (!std::isfinite(p_ms) || p_ms <= 16.7) {
		return 0;
	}
	if (p_ms <= 33.0) {
		return 1;
	}
	if (p_ms <= 50.0) {
		return 2;
	}
	return 3;
}

double DebugProbesNative::pct(const Array &p_values, double p_q) const {
	if (p_values.is_empty()) {
		return 0.0;
	}
	std::vector<double> vals;
	vals.reserve(static_cast<size_t>(p_values.size()));
	for (int i = 0; i < p_values.size(); ++i) {
		double v = static_cast<double>(p_values[i]);
		vals.push_back(std::isfinite(v) ? v : 0.0);
	}
	return pct_ceil_vec(vals, clamp_d(p_q, 0.0, 1.0));
}

double DebugProbesNative::pct_floor(const PackedFloat64Array &p_values, double p_q) const {
	int n = static_cast<int>(p_values.size());
	if (n == 0) {
		return 0.0;
	}
	std::vector<double> vals;
	vals.reserve(static_cast<size_t>(n));
	const double *ptr = p_values.ptr();
	for (int i = 0; i < n; ++i) {
		vals.push_back(std::isfinite(ptr[i]) ? ptr[i] : 0.0);
	}
	return pct_floor_vec(vals, clamp_d(p_q, 0.0, 1.0));
}

Array DebugProbesNative::sort_top_counts(const Dictionary &p_counts, int p_limit) const {
	Array keys = p_counts.keys();
	std::vector<std::pair<int64_t, String>> items;
	items.reserve(static_cast<size_t>(keys.size()));
	for (int i = 0; i < keys.size(); ++i) {
		Variant k = keys[i];
		items.emplace_back(static_cast<int64_t>(p_counts[k]), String(k));
	}
	std::stable_sort(items.begin(), items.end(),
			[](const auto &a, const auto &b) { return a.first > b.first; });
	int limit = p_limit < 0 ? static_cast<int>(items.size()) : std::min(p_limit, static_cast<int>(items.size()));
	Array out;
	for (int i = 0; i < limit; ++i) {
		Array row;
		row.push_back(items[static_cast<size_t>(i)].first);
		row.push_back(items[static_cast<size_t>(i)].second);
		out.push_back(row);
	}
	return out;
}

// --- DebugOverlay -------------------------------------------------------------------------------

String DebugProbesNative::format_big(int64_t p_n) const {
	return fmt_big_int(p_n);
}

String DebugProbesNative::addon_id_of(const String &p_node_name) const {
	return p_node_name.trim_prefix("Addon_").replace("_", "-");
}

double DebugProbesNative::spike_arg_ms(const PackedStringArray &p_args, double p_default_ms) const {
	for (int i = 0; i < p_args.size(); ++i) {
		const String &a = p_args[i];
		if (a == "--spike-log") {
			return p_default_ms;
		}
		if (a.begins_with("--spike-log=")) {
			String v = a.get_slice("=", 1);
			if (v.is_valid_float()) {
				return clamp_d(v.to_float(), 1.0, 10000.0);
			}
			return p_default_ms;
		}
	}
	return -1.0;
}

String DebugProbesNative::spike_arg_path(const PackedStringArray &p_args, const String &p_default_path) const {
	String out = p_default_path;
	for (int i = 0; i < p_args.size(); ++i) {
		const String &a = p_args[i];
		if (a.begins_with("--spike-log-path=")) {
			String p = a.substr(17).strip_edges();
			if (!p.is_empty()) {
				out = p;
			}
		}
	}
	return out;
}

String DebugProbesNative::spike_header(bool p_threaded, bool p_has_rd) const {
	String out = "# render: draw calls view/shadow, the viewport's measured cpu/gpu ms";
	if (p_has_rd) {
		out += ", stages cpu/gpu ms (the last frame the GPU finished)";
		out += " (stages need Godot started with --gpu-profile)";
	} else {
		out += " (no renderer here: none)";
	}
	if (p_threaded) {
		out += "; render thread on: no draw bucket, \"wait for renderer\" is the main thread waiting for the render thread's last frame";
	}
	return out;
}

Array DebugProbesNative::spike_split(int64_t p_end, int64_t p_deferred, int64_t p_pre,
		int64_t p_post, int64_t p_now, bool p_threaded) const {
	int64_t deferred_end = (p_deferred > p_end && p_deferred <= p_now) ? p_deferred : p_end;
	Array out;
	if (p_threaded) {
		if (p_pre >= deferred_end && p_pre > p_end && p_pre <= p_now) {
			out.push_back(deferred_end - p_end);
			out.push_back(p_pre - deferred_end);
			out.push_back(p_now - p_pre);
			return out;
		}
		out.push_back(deferred_end - p_end);
		out.push_back(int64_t(-1));
		out.push_back(p_now - deferred_end);
		return out;
	}
	if (p_pre > p_end && p_post > p_pre && p_post <= p_now) {
		out.push_back(p_pre - p_end);
		out.push_back(p_post - p_pre);
		out.push_back(p_now - p_post);
		return out;
	}
	out.push_back(deferred_end - p_end);
	out.push_back(int64_t(-1));
	out.push_back(p_now - deferred_end);
	return out;
}

String DebugProbesNative::spike_cam_text(const String &p_mode, double p_speed, bool p_cut,
		int64_t p_pipelines, double p_cpu_ms, double p_wall_ms) const {
	String speed_str = (!std::isfinite(p_speed) || p_speed < 0.0) ? String("-") : fmt_fixed(p_speed, 0);
	String out = "cam " + p_mode + " " + speed_str + (p_cut ? " cut" : "");
	out += ", pipelines " + String::num_int64(p_pipelines);
	if (std::isfinite(p_cpu_ms) && p_cpu_ms >= 0.0) {
		out += ", cpu " + fmt_fixed(p_cpu_ms, 1) + " of " + fmt_fixed(p_wall_ms, 1) + " ms";
	}
	return out;
}

String DebugProbesNative::spike_render_part(const Dictionary &p_rs, const Array &p_stages) const {
	int64_t vdraws = p_rs.has("view_draws") ? static_cast<int64_t>(p_rs["view_draws"]) : 0;
	int64_t sdraws = p_rs.has("shadow_draws") ? static_cast<int64_t>(p_rs["shadow_draws"]) : 0;
	String out = "render draws " + String::num_int64(vdraws) + "/" + String::num_int64(sdraws);
	if (p_rs.has("cpu_ms") || p_rs.has("gpu_ms")) {
		double cpu_ms = p_rs.has("cpu_ms") ? finite_or(static_cast<double>(p_rs["cpu_ms"])) : 0.0;
		double gpu_ms = p_rs.has("gpu_ms") ? finite_or(static_cast<double>(p_rs["gpu_ms"])) : 0.0;
		out += ", viewport " + fmt_fixed(cpu_ms, 1) + "/" + fmt_fixed(gpu_ms, 1);
	}
	if (!p_stages.is_empty()) {
		PackedStringArray parts;
		for (int i = 0; i < p_stages.size(); ++i) {
			Array st = p_stages[i];
			if (st.size() >= 3) {
				parts.push_back(String(st[0]) + " " + fmt_fixed(static_cast<double>(st[1]), 1) + "/" +
						fmt_fixed(static_cast<double>(st[2]), 1));
			}
		}
		out += ", stages " + String(", ").join(parts);
	}
	return out;
}

Dictionary DebugProbesNative::spike_deltas(const Dictionary &p_a, const Dictionary &p_b) const {
	Dictionary out;
	Array groups = p_b.keys();
	for (int gi = 0; gi < groups.size(); ++gi) {
		Variant group = groups[gi];
		Dictionary da = p_a.has(group) ? Dictionary(p_a[group]) : Dictionary();
		Dictionary db = p_b[group];
		Array keys = db.keys();
		for (int ki = 0; ki < keys.size(); ++ki) {
			Variant k = keys[ki];
			int64_t vb = static_cast<int64_t>(db[k]);
			int64_t va = da.has(k) ? static_cast<int64_t>(da[k]) : 0;
			int64_t d = vb - va;
			if (d != 0) {
				out[String(group) + "." + String(k)] = d;
			}
		}
	}
	return out;
}

String DebugProbesNative::spike_line(int64_t p_frame_us, int64_t p_scripts_us, const Array &p_split,
		const Dictionary &p_scripts, const Dictionary &p_deltas, int64_t p_nodes, double p_at_s,
		bool p_threaded, const String &p_render, const String &p_cam, const Array &p_slowest_msg) const {
	int64_t sp0 = p_split.size() > 0 ? static_cast<int64_t>(p_split[0]) : 0;
	int64_t sp1 = p_split.size() > 1 ? static_cast<int64_t>(p_split[1]) : -1;
	int64_t sp2 = p_split.size() > 2 ? static_cast<int64_t>(p_split[2]) : 0;

	PackedStringArray parts;
	String mid_label = p_threaded ? "wait for renderer" : "draw";
	String mid_val = sp1 < 0 ? String("-") : fmt_fixed(static_cast<double>(sp1) / 1000.0, 1);
	parts.push_back(String("t ") + fmt_fixed(p_at_s, 1) + "s frame " +
			fmt_fixed(static_cast<double>(p_frame_us) / 1000.0, 1) + " ms: scripts " +
			fmt_fixed(static_cast<double>(p_scripts_us) / 1000.0, 1) + ", deferred+frees " +
			fmt_fixed(static_cast<double>(sp0) / 1000.0, 1) + ", " + mid_label + " " + mid_val +
			", rest " + fmt_fixed(static_cast<double>(sp2) / 1000.0, 1));

	std::vector<std::pair<String, int64_t>> top;
	std::vector<std::pair<String, int64_t>> by_addon;
	int64_t addons_us = 0;
	Array skeys = p_scripts.keys();
	for (int i = 0; i < skeys.size(); ++i) {
		String key = String(skeys[i]);
		int64_t val = static_cast<int64_t>(p_scripts[skeys[i]]);
		if (key.begins_with("addon ")) {
			by_addon.emplace_back(key.trim_prefix("addon "), val);
			addons_us += val;
		} else if (key == "Addons") {
			addons_us += val;
		} else {
			top.emplace_back(key, val);
		}
	}
	if (addons_us > 0 || p_scripts.has("Addons")) {
		top.emplace_back(String("Addons"), addons_us);
	}
	std::stable_sort(top.begin(), top.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
	PackedStringArray tops;
	int top_n = std::min(5, static_cast<int>(top.size()));
	for (int i = 0; i < top_n; ++i) {
		tops.push_back(top[static_cast<size_t>(i)].first + " " +
				fmt_fixed(static_cast<double>(top[static_cast<size_t>(i)].second) / 1000.0, 1));
	}
	if (!tops.is_empty()) {
		parts.push_back("top " + String(", ").join(tops));
	}

	std::stable_sort(by_addon.begin(), by_addon.end(),
			[](const auto &a, const auto &b) { return a.second > b.second; });
	PackedStringArray adds;
	int add_n = std::min(3, static_cast<int>(by_addon.size()));
	for (int i = 0; i < add_n; ++i) {
		if (by_addon[static_cast<size_t>(i)].second >= 100) {
			adds.push_back(by_addon[static_cast<size_t>(i)].first + " " +
					fmt_fixed(static_cast<double>(by_addon[static_cast<size_t>(i)].second) / 1000.0, 1));
		}
	}
	if (!adds.is_empty()) {
		parts.push_back("addons " + String(", ").join(adds));
	}

	std::vector<String> counts_vec;
	std::vector<std::pair<String, int64_t>> times;
	Array dkeys = p_deltas.keys();
	for (int i = 0; i < dkeys.size(); ++i) {
		String k = String(dkeys[i]);
		int64_t v = static_cast<int64_t>(p_deltas[dkeys[i]]);
		String slice1 = k.get_slice(".", 1);
		if (k.begins_with("pt.") || k.begins_with("world.") || slice1.begins_with("us_")) {
			if (v >= 1000) {
				times.emplace_back(slice1, v);
			}
		} else {
			counts_vec.push_back(slice1 + " " + String::num_int64(v));
		}
	}
	std::stable_sort(times.begin(), times.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
	PackedStringArray ts;
	int ts_n = std::min(6, static_cast<int>(times.size()));
	for (int i = 0; i < ts_n; ++i) {
		ts.push_back(times[static_cast<size_t>(i)].first + " " +
				fmt_fixed(static_cast<double>(times[static_cast<size_t>(i)].second) / 1000.0, 1));
	}
	if (!ts.is_empty()) {
		parts.push_back("parts " + String(", ").join(ts));
	}

	std::sort(counts_vec.begin(), counts_vec.end());
	PackedStringArray counts;
	for (const String &c : counts_vec) {
		counts.push_back(c);
	}
	String nodes_str = p_nodes >= 0 ? ("+" + String::num_int64(p_nodes)) : String::num_int64(p_nodes);
	counts.push_back("nodes " + nodes_str);
	parts.push_back("counts " + String(", ").join(counts));

	if (p_slowest_msg.size() >= 2 && String(p_slowest_msg[0]) != "") {
		parts.push_back("slowest message " + String(p_slowest_msg[0]) + " " +
				fmt_fixed(static_cast<double>(p_slowest_msg[1]) / 1000.0, 1));
	}
	if (!p_render.is_empty()) {
		parts.push_back(p_render);
	}
	if (!p_cam.is_empty()) {
		parts.push_back(p_cam);
	}
	return String(" | ").join(parts);
}

String DebugProbesNative::top_scripts_line(const Dictionary &p_proc_ema) const {
	std::vector<std::pair<String, double>> items;
	Array keys = p_proc_ema.keys();
	items.reserve(static_cast<size_t>(keys.size()));
	for (int i = 0; i < keys.size(); ++i) {
		double ms = finite_or(static_cast<double>(p_proc_ema[keys[i]]));
		if (ms >= 0.05) {
			items.emplace_back(String(keys[i]), ms);
		}
	}
	if (items.empty()) {
		return "";
	}
	std::stable_sort(items.begin(), items.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
	int count = std::min(5, static_cast<int>(items.size()));
	PackedStringArray parts;
	for (int i = 0; i < count; ++i) {
		parts.push_back(items[static_cast<size_t>(i)].first + " " + fmt_fixed(items[static_cast<size_t>(i)].second, 1));
	}
	return "Top scripts (ms): " + String(" | ").join(parts);
}

Dictionary DebugProbesNative::proc_end_frame(const Dictionary &p_proc_frame, Dictionary p_proc_ema,
		double p_total_ms, bool p_has_sample, double p_peak_ms, double p_peak_cur,
		int64_t p_peak_at, int64_t p_now_usec) const {
	int64_t total_usec = 0;
	Array fkeys = p_proc_frame.keys();
	for (int i = 0; i < fkeys.size(); ++i) {
		const Variant &k = fkeys[i];
		int64_t u = static_cast<int64_t>(p_proc_frame[k]);
		total_usec += u;
		double bucket_ms = static_cast<double>(u) / 1000.0;
		if (!p_proc_ema.has(k)) {
			p_proc_ema[k] = bucket_ms;
		} else {
			double prev = finite_or(static_cast<double>(p_proc_ema[k]));
			p_proc_ema[k] = prev + (bucket_ms - prev) * 0.15;
		}
	}
	Array ekeys = p_proc_ema.keys();
	for (int i = 0; i < ekeys.size(); ++i) {
		const Variant &k = ekeys[i];
		if (!p_proc_frame.has(k)) {
			double prev = finite_or(static_cast<double>(p_proc_ema[k]));
			p_proc_ema[k] = prev + (0.0 - prev) * 0.15;
		}
	}
	double total_ms = static_cast<double>(total_usec) / 1000.0;
	double peak_cur = std::max(finite_or(p_peak_cur), total_ms);
	double peak_ms = finite_or(p_peak_ms);
	int64_t peak_at = p_peak_at;
	if (p_now_usec - peak_at >= 1000000) {
		peak_ms = peak_cur;
		peak_cur = 0.0;
		peak_at = p_now_usec;
	}
	double next_total = p_has_sample ? (finite_or(p_total_ms) + (total_ms - finite_or(p_total_ms)) * 0.15) : total_ms;
	Dictionary out;
	out["total_ms"] = next_total;
	out["has_sample"] = true;
	out["peak_ms"] = peak_ms;
	out["peak_cur"] = peak_cur;
	out["peak_at"] = peak_at;
	return out;
}

// --- RenderStats --------------------------------------------------------------------------------

String DebugProbesNative::render_stage_of(const String &p_step) const {
	return stage_of_step(p_step);
}

Array DebugProbesNative::render_stages(const Dictionary &p_gpu, const Dictionary &p_cpu) const {
	static const char *const kStages[7] = {
		"shadows", "pre-pass", "opaque", "motion", "transparent", "post", "rest",
	};
	double sums[7][2] = {};
	auto stage_index = [](const String &st) -> int {
		for (int i = 0; i < 7; ++i) {
			if (st == kStages[i]) {
				return i;
			}
		}
		return 6;
	};
	Array gkeys = p_gpu.keys();
	for (int i = 0; i < gkeys.size(); ++i) {
		String step = String(gkeys[i]);
		int idx = stage_index(stage_of_step(step));
		sums[idx][1] += finite_or(static_cast<double>(p_gpu[gkeys[i]]));
	}
	Array ckeys = p_cpu.keys();
	for (int i = 0; i < ckeys.size(); ++i) {
		String step = String(ckeys[i]);
		int idx = stage_index(stage_of_step(step));
		sums[idx][0] += finite_or(static_cast<double>(p_cpu[ckeys[i]]));
	}
	Array out;
	for (int i = 0; i < 7; ++i) {
		Array row;
		row.push_back(String(kStages[i]));
		row.push_back(sums[i][0]);
		row.push_back(sums[i][1]);
		out.push_back(row);
	}
	return out;
}

Array DebugProbesNative::fold_render_steps(const Array &p_raw_steps) const {
	if (p_raw_steps.size() < 2) {
		return Array();
	}
	Array out;
	for (int side = 0; side < 2; ++side) {
		Dictionary src = p_raw_steps[side];
		Dictionary into;
		Array keys = src.keys();
		for (int i = 0; i < keys.size(); ++i) {
			String name = String(keys[i]);
			if (name.begins_with("vp_")) {
				name = name.get_slice("_", 0) + "_" + name.get_slice("_", 1);
			}
			double prev = into.has(name) ? finite_or(static_cast<double>(into[name])) : 0.0;
			double val = finite_or(static_cast<double>(src[keys[i]]));
			into[name] = snap_val(prev + val, 0.001);
		}
		out.push_back(into);
	}
	return out;
}

// --- StutterProbe -------------------------------------------------------------------------------

String DebugProbesNative::digitless(const String &p_name) const {
	String out;
	for (int i = 0; i < p_name.length(); ++i) {
		char32_t ch = p_name[i];
		if (!(ch >= '0' && ch <= '9') && ch != '-' && ch != '_' && ch != '@') {
			out += String::chr(ch);
		}
	}
	return out.left(24);
}

Dictionary DebugProbesNative::summarize_frames(const Array &p_frames) const {
	int n = p_frames.size();
	std::vector<double> ms;
	ms.reserve(static_cast<size_t>(n));
	int over16 = 0;
	int over33 = 0;
	int over50 = 0;
	double totals[5] = {0.0, 0.0, 0.0, 0.0, 0.0};
	double slow_totals[5] = {0.0, 0.0, 0.0, 0.0, 0.0};
	Dictionary segments;

	std::vector<double> col6;
	std::vector<double> col7;
	std::vector<double> col12;
	std::vector<double> col16;
	std::vector<double> col17;

	std::vector<std::pair<double, int>> order_idx;
	order_idx.reserve(static_cast<size_t>(n));

	for (int i = 0; i < n; ++i) {
		Array r = p_frames[i];
		if (r.is_empty()) {
			continue;
		}
		double fms = finite_or(static_cast<double>(r[0]));
		ms.push_back(fms);
		order_idx.emplace_back(fms, i);
		for (int k = 0; k < 5 && (k + 1) < r.size(); ++k) {
			double v = finite_or(static_cast<double>(r[k + 1]));
			totals[k] += v;
			if (fms > 33.0) {
				slow_totals[k] += v;
			}
		}
		if (fms > 16.7) {
			over16 += 1;
		}
		if (fms > 33.0) {
			over33 += 1;
			if (r.size() > 14 && r[14].get_type() == Variant::DICTIONARY) {
				Dictionary seg = r[14];
				Array skeys = seg.keys();
				for (int si = 0; si < skeys.size(); ++si) {
					const Variant &k = skeys[si];
					double prev = segments.has(k) ? finite_or(static_cast<double>(segments[k])) : 0.0;
					double add = finite_or(static_cast<double>(seg[k]));
					segments[k] = snap_val(prev + add, 0.1);
				}
			}
		}
		if (fms > 50.0) {
			over50 += 1;
		}
		auto push_col = [&](int col, std::vector<double> &dst) {
			if (r.size() > col) {
				double v = static_cast<double>(r[col]);
				if (std::isfinite(v) && v >= 0.0) {
					dst.push_back(v);
				}
			}
		};
		push_col(6, col6);
		push_col(7, col7);
		push_col(12, col12);
		push_col(16, col16);
		push_col(17, col17);
	}

	std::stable_sort(order_idx.begin(), order_idx.end(),
			[](const auto &a, const auto &b) { return a.first > b.first; });
	Array worst_frames;
	int wf_count = std::min(15, static_cast<int>(order_idx.size()));
	for (int i = 0; i < wf_count; ++i) {
		worst_frames.push_back(p_frames[order_idx[static_cast<size_t>(i)].second]);
	}

	std::vector<double> ms_copy = ms;
	Dictionary main_total;
	main_total["models"] = totals[0];
	main_total["lods"] = totals[1];
	main_total["rebuild"] = totals[2];
	main_total["terrain"] = totals[3];
	main_total["handle"] = totals[4];

	Dictionary main_slow;
	main_slow["models"] = slow_totals[0];
	main_slow["lods"] = slow_totals[1];
	main_slow["rebuild"] = slow_totals[2];
	main_slow["terrain"] = slow_totals[3];
	main_slow["handle"] = slow_totals[4];

	Dictionary out;
	out["frames"] = n;
	out["p50"] = pct_ceil_vec(ms, 0.5);
	out["p99"] = pct_ceil_vec(ms, 0.99);
	out["worst"] = pct_ceil_vec(ms_copy, 1.0);
	out["over16"] = over16;
	out["over33"] = over33;
	out["over50"] = over50;
	out["render_cpu_p50"] = snap_val(pct_ceil_vec(col6, 0.5), 0.01);
	out["gpu_p50"] = snap_val(pct_ceil_vec(col7, 0.5), 0.01);
	out["gpu_p99"] = snap_val(pct_ceil_vec(col7, 0.99), 0.01);
	out["process_p50"] = snap_val(pct_ceil_vec(col12, 0.5), 0.01);
	out["process_p99"] = snap_val(pct_ceil_vec(col12, 0.99), 0.01);
	out["draw_calls_p50"] = pct_ceil_vec(col16, 0.5);
	out["primitives_p50"] = pct_ceil_vec(col17, 0.5);
	out["main_ms_total"] = main_total;
	out["main_ms_in_frames_over_33"] = main_slow;
	out["segments_in_frames_over_33"] = segments;
	out["worst_frames"] = worst_frames;
	return out;
}

PackedStringArray DebugProbesNative::format_windows(const Array &p_frames) const {
	PackedStringArray lines;
	int n = p_frames.size();
	double t = 0.0;
	Array window;
	for (int i = 0; i < n; ++i) {
		Array r = p_frames[i];
		window.push_back(r);
		double fms = r.size() > 0 ? finite_or(static_cast<double>(r[0])) : 0.0;
		t += fms / 1000.0;
		if (t < 5.0 && i != n - 1) {
			continue;
		}
		int wlen = window.size();
		Dictionary most;
		Dictionary segs;
		for (int wi = 0; wi < wlen; ++wi) {
			Array w = window[wi];
			if (w.size() > 18 && w[18].get_type() == Variant::DICTIONARY) {
				Dictionary alive = w[18];
				Array akeys = alive.keys();
				for (int ai = 0; ai < akeys.size(); ++ai) {
					String k = String(akeys[ai]);
					Variant val = alive[akeys[ai]];
					if (k.begins_with("ms_")) {
						double prev = most.has(k) ? finite_or(static_cast<double>(most[k])) : 0.0;
						most[k] = prev + finite_or(static_cast<double>(val)) / static_cast<double>(wlen);
					} else if (val.get_type() == Variant::INT || val.get_type() == Variant::FLOAT) {
						int64_t prev = most.has(k) ? static_cast<int64_t>(most[k]) : 0;
						most[k] = std::max(prev, static_cast<int64_t>(val));
					}
				}
			}
			if (w.size() > 14 && w[14].get_type() == Variant::DICTIONARY) {
				Dictionary seg = w[14];
				Array skeys = seg.keys();
				for (int si = 0; si < skeys.size(); ++si) {
					const Variant &k = skeys[si];
					double prev = segs.has(k) ? finite_or(static_cast<double>(segs[k])) : 0.0;
					segs[k] = prev + finite_or(static_cast<double>(seg[k])) / static_cast<double>(wlen);
				}
			}
		}
		Array mkeys = most.keys();
		for (int mi = 0; mi < mkeys.size(); ++mi) {
			String k = String(mkeys[mi]);
			if (k.begins_with("ms_")) {
				most[k] = snap_val(static_cast<double>(most[k]), 0.01);
			}
		}
		Array skeys = segs.keys();
		for (int si = 0; si < skeys.size(); ++si) {
			const Variant &k = skeys[si];
			double sv = snap_val(static_cast<double>(segs[k]), 0.01);
			if (sv < 0.2) {
				segs.erase(k);
			} else {
				segs[k] = sv;
			}
		}
		Dictionary s = summarize_frames(window);
		String line = vformat(
				"WINDOW %3d frames | p50 %5.1f p99 %5.1f ms | process p50 %5.2f | gpu p50 %5.2f | draws %d | prims %d | most %s | mean ms by subtree %s",
				wlen, static_cast<double>(s["p50"]), static_cast<double>(s["p99"]),
				static_cast<double>(s["process_p50"]), static_cast<double>(s["gpu_p50"]),
				static_cast<int64_t>(s["draw_calls_p50"]), static_cast<int64_t>(s["primitives_p50"]),
				JSON::stringify(most), JSON::stringify(segs));
		lines.push_back(line);
		window = Array();
		t = 0.0;
	}
	return lines;
}

PackedStringArray DebugProbesNative::format_seconds(const Array &p_frames) const {
	PackedStringArray lines;
	int n_frames = p_frames.size();
	double t = 0.0;
	Array second;
	int sec_num = 0;
	for (int i = 0; i < n_frames; ++i) {
		Array r = p_frames[i];
		second.push_back(r);
		double fms = r.size() > 0 ? finite_or(static_cast<double>(r[0])) : 0.0;
		t += fms / 1000.0;
		if (t < 1.0 && i != n_frames - 1) {
			continue;
		}
		sec_num += 1;
		Dictionary parts;
		double worst = 0.0;
		int over50 = 0;
		for (int wi = 0; wi < second.size(); ++wi) {
			Array w = second[wi];
			double wms = w.size() > 0 ? finite_or(static_cast<double>(w[0])) : 0.0;
			worst = std::max(worst, wms);
			if (wms > 50.0) {
				over50 += 1;
			}
			if (w.size() > 19 && w[19].get_type() == Variant::DICTIONARY) {
				Dictionary ph = w[19];
				Array pkeys = ph.keys();
				for (int pi = 0; pi < pkeys.size(); ++pi) {
					String k = String(pkeys[pi]);
					if (is_second_part_key(k)) {
						double prev = parts.has(k) ? finite_or(static_cast<double>(parts[k])) : 0.0;
						parts[k] = snap_val(prev + finite_or(static_cast<double>(ph[pkeys[pi]])), 0.01);
					}
				}
			}
		}
		std::vector<std::pair<String, double>> top;
		Array pk = parts.keys();
		top.reserve(static_cast<size_t>(pk.size()));
		for (int pi = 0; pi < pk.size(); ++pi) {
			String k = String(pk[pi]);
			top.emplace_back(k, finite_or(static_cast<double>(parts[pk[pi]])));
		}
		std::stable_sort(top.begin(), top.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
		Dictionary shown;
		int show_n = std::min(6, static_cast<int>(top.size()));
		for (int si = 0; si < show_n; ++si) {
			shown[top[static_cast<size_t>(si)].first] = top[static_cast<size_t>(si)].second;
		}
		Array back_r = second[second.size() - 1];
		Dictionary last = (back_r.size() > 19 && back_r[19].get_type() == Variant::DICTIONARY)
				? Dictionary(back_r[19]) : Dictionary();
		String line = vformat(
				"AFTER SHOT second %2d: frames %3d | worst %6.1f ms | over 50 ms %d | still to free %s chunks (%s drawn, %s nodes), %s records | most %s",
				sec_num, second.size(), worst, over50,
				String(last.get("q_free", "?")), String(last.get("q_free_drawn", "?")),
				String(last.get("q_free_drawn_nodes", "?")), String(last.get("q_free_records", "?")),
				JSON::stringify(shown));
		lines.push_back(line);
		second = Array();
		t = 0.0;
	}
	return lines;
}

Dictionary DebugProbesNative::step_medians(const Array &p_frames) const {
	std::unordered_map<std::string, std::vector<double>> by;
	std::vector<String> order;
	for (int i = 0; i < p_frames.size(); ++i) {
		Array r = p_frames[i];
		if (r.size() > 21 && r[21].get_type() == Variant::DICTIONARY) {
			Dictionary d = r[21];
			Array keys = d.keys();
			for (int ki = 0; ki < keys.size(); ++ki) {
				String ks = String(keys[ki]);
				CharString cs = ks.utf8();
				std::string sk(cs.get_data() ? cs.get_data() : "");
				if (by.find(sk) == by.end()) {
					order.push_back(ks);
				}
				by[sk].push_back(finite_or(static_cast<double>(d[keys[ki]])));
			}
		}
	}
	Dictionary out;
	for (const String &ks : order) {
		CharString cs = ks.utf8();
		std::string sk(cs.get_data() ? cs.get_data() : "");
		double m = pct_ceil_vec(by[sk], 0.5);
		if (m > 0.05) {
			out[ks] = snap_val(m, 0.01);
		}
	}
	return out;
}

Dictionary DebugProbesNative::segments_from_marks(const Array &p_marks_at_label,
		int64_t p_start_at, double p_min_ms, bool p_deep) const {
	std::vector<std::pair<int64_t, String>> order;
	order.reserve(static_cast<size_t>(p_marks_at_label.size()));
	for (int i = 0; i < p_marks_at_label.size(); ++i) {
		Array e = p_marks_at_label[i];
		if (e.size() < 2) {
			continue;
		}
		int64_t at = static_cast<int64_t>(e[0]);
		if (at >= p_start_at) {
			order.emplace_back(at, String(e[1]));
		}
	}
	std::stable_sort(order.begin(), order.end(), [](const auto &a, const auto &b) { return a.first < b.first; });
	Dictionary out;
	int64_t last = p_start_at;
	String label = "before";
	double step = p_min_ms < 0.1 ? 0.01 : 0.1;
	for (const auto &entry : order) {
		double ms = static_cast<double>(entry.first - last) / 1000.0;
		if (ms > p_min_ms) {
			String key = (label == "before" && !p_deep) ? String("before") : entry.second;
			double prev = out.has(key) ? finite_or(static_cast<double>(out[key])) : 0.0;
			out[key] = snap_val(prev + ms, step);
		}
		label = "";
		last = entry.first;
	}
	return out;
}

Dictionary DebugProbesNative::fly_step_pose(int p_code, double p_f, double p_delta, double p_fly_speed,
		const Vector3 &p_eye, const Vector3 &p_from, const Vector3 &p_blend_from,
		double p_yaw, double p_yaw_from) const {
	constexpr int FLY_LEG = -7;
	constexpr int FLY_CLIMB = -8;
	constexpr int FLY_LOOK = -9;
	constexpr int FLY_DESCEND = -10;
	constexpr int FLY_BLEND = -11;
	constexpr int FLY_GLIDE = -13;
	constexpr int FLY_CUT = -14;
	constexpr double FLY_HEIGHT = 40.0;
	constexpr double FLY_TOP = 300.0;
	constexpr double FLY_PITCH_RAD = 30.0 * kPi / 180.0;
	constexpr double BLEND_TILES = 1500.0;
	constexpr double CUT_TILES = 400.0;

	Vector3 eye = p_eye;
	double yaw = finite_or(p_yaw);
	double f = clamp_d(p_f, 0.0, 1.0);
	double dt = finite_or(p_delta);
	double speed = finite_or(p_fly_speed, 64.0);
	Vector3 dir(static_cast<real_t>(std::cos(yaw)), 0.0f, static_cast<real_t>(std::sin(yaw)));

	if (p_code == FLY_LEG) {
		eye += dir * static_cast<real_t>(speed * dt);
	} else if (p_code == FLY_CLIMB) {
		eye.y = static_cast<real_t>(p_from.y + (FLY_TOP - p_from.y) * f);
	} else if (p_code == FLY_DESCEND) {
		eye.y = static_cast<real_t>(p_from.y + (FLY_HEIGHT - p_from.y) * f);
	} else if (p_code == FLY_LOOK) {
		yaw = finite_or(p_yaw_from) + kPi * f;
	} else if (p_code == FLY_BLEND) {
		double s = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
		eye = p_from + dir * static_cast<real_t>(BLEND_TILES * s);
	} else if (p_code == FLY_GLIDE) {
		double s = f * f * (3.0 - 2.0 * f);
		eye = p_from.lerp(p_blend_from, static_cast<real_t>(s));
	} else if (p_code == FLY_CUT) {
		eye += dir * static_cast<real_t>(CUT_TILES);
	}

	double pitch_cos = std::cos(FLY_PITCH_RAD);
	double pitch_sin = std::sin(FLY_PITCH_RAD);
	Vector3 look(static_cast<real_t>(std::cos(yaw) * pitch_cos),
			static_cast<real_t>(-pitch_sin),
			static_cast<real_t>(std::sin(yaw) * pitch_cos));
	Dictionary out;
	out["eye"] = eye;
	out["yaw"] = yaw;
	out["look"] = look;
	return out;
}

Dictionary DebugProbesNative::compute_latency_stats(const Array &p_lat,
		const Array &p_load_frames, const Array &p_walk_frames) const {
	std::vector<double> lat_ms;
	std::vector<double> near_ms;
	lat_ms.reserve(static_cast<size_t>(p_lat.size()));
	for (int i = 0; i < p_lat.size(); ++i) {
		Array r = p_lat[i];
		if (!r.is_empty()) {
			lat_ms.push_back(finite_or(static_cast<double>(r[0])));
		}
		if (r.size() > 2) {
			double v = static_cast<double>(r[2]);
			if (std::isfinite(v) && v >= 0.0) {
				near_ms.push_back(v);
			}
		}
	}

	auto msg_stats = [](const Array &frames) -> Dictionary {
		std::vector<double> counts;
		std::vector<double> ages;
		for (int i = 0; i < frames.size(); ++i) {
			Array r = frames[i];
			if (r.size() > 19 && r[19].get_type() == Variant::DICTIONARY) {
				Dictionary ph = r[19];
				counts.push_back(finite_or(static_cast<double>(ph.get("q_messages", 0))));
				ages.push_back(finite_or(static_cast<double>(ph.get("q_messages_ms", 0))));
			}
		}
		Dictionary d;
		d["c50"] = pct_ceil_vec(counts, 0.5);
		d["c99"] = pct_ceil_vec(counts, 0.99);
		d["cmax"] = pct_ceil_vec(counts, 1.0);
		d["a50"] = pct_ceil_vec(ages, 0.5);
		d["a99"] = pct_ceil_vec(ages, 0.99);
		d["amax"] = pct_ceil_vec(ages, 1.0);
		return d;
	};

	Dictionary out;
	out["lat_n"] = static_cast<int>(lat_ms.size());
	out["lat_p50"] = pct_ceil_vec(lat_ms, 0.5);
	out["lat_p99"] = pct_ceil_vec(lat_ms, 0.99);
	out["lat_worst"] = pct_ceil_vec(lat_ms, 1.0);
	out["near_n"] = static_cast<int>(near_ms.size());
	out["near_p50"] = pct_ceil_vec(near_ms, 0.5);
	out["near_p99"] = pct_ceil_vec(near_ms, 0.99);
	out["near_worst"] = pct_ceil_vec(near_ms, 1.0);
	out["load_msg"] = msg_stats(p_load_frames);
	out["walk_msg"] = msg_stats(p_walk_frames);
	return out;
}

// --- SoakProbe ----------------------------------------------------------------------------------

void DebugProbesNative::soak_reset() {
	soak_frames_.clear();
	soak_process_ms_.clear();
}

void DebugProbesNative::soak_push_frame(double p_frame_ms, double p_process_ms) {
	soak_frames_.push_back(finite_or(p_frame_ms));
	soak_process_ms_.push_back(finite_or(p_process_ms));
}

Dictionary DebugProbesNative::soak_build_sample(const Dictionary &p_snapshot) {
	Dictionary s = p_snapshot.duplicate();
	std::sort(soak_frames_.begin(), soak_frames_.end());
	int over16 = 0;
	int over33 = 0;
	for (double ms : soak_frames_) {
		if (ms > 16.7) {
			over16 += 1;
		}
		if (ms > 33.3) {
			over33 += 1;
		}
	}
	int fn = static_cast<int>(soak_frames_.size());
	s["frames"] = fn;
	s["p50"] = fn > 0 ? snap_val(soak_frames_[static_cast<size_t>(fn / 2)], 0.01) : 0.0;
	s["p99"] = fn > 0 ? snap_val(soak_frames_[static_cast<size_t>(std::min(fn - 1, static_cast<int>(fn * 0.99)))], 0.01) : 0.0;
	s["worst"] = fn > 0 ? snap_val(soak_frames_[static_cast<size_t>(fn - 1)], 0.01) : 0.0;
	s["over16"] = over16;
	s["over33"] = over33;
	s["process_p50"] = snap_val(pct_floor_vec(soak_process_ms_, 0.5), 0.01);
	s["process_p99"] = snap_val(pct_floor_vec(soak_process_ms_, 0.99), 0.01);
	soak_frames_.clear();
	soak_process_ms_.clear();
	return s;
}

Dictionary DebugProbesNative::soak_summarize(const Array &p_samples, double p_elapsed_sec,
		int64_t p_builds, int64_t p_builds_seen, int64_t p_mines_seen, double p_sample_interval) const {
	if (p_samples.is_empty()) {
		return Dictionary();
	}
	int n = p_samples.size();
	Dictionary first = p_samples[0];
	Dictionary last = p_samples[n - 1];
	int64_t all_frames = 0;
	int64_t over16 = 0;
	int64_t over33 = 0;
	double worst_all = 0.0;
	double ups_min = 0.0;
	bool has_ups = false;
	std::vector<double> p99s;
	p99s.reserve(static_cast<size_t>(n));
	for (int i = 0; i < n; ++i) {
		Dictionary s = p_samples[i];
		all_frames += static_cast<int64_t>(s.get("frames", 0));
		over16 += static_cast<int64_t>(s.get("over16", 0));
		over33 += static_cast<int64_t>(s.get("over33", 0));
		double w = finite_or(static_cast<double>(s.get("worst", 0.0)));
		if (i == 0 || w > worst_all) {
			worst_all = w;
		}
		p99s.push_back(finite_or(static_cast<double>(s.get("p99", 0.0))));
		if (i >= 1) {
			double u = finite_or(static_cast<double>(s.get("ups", 0.0)));
			if (!has_ups || u < ups_min) {
				ups_min = u;
				has_ups = true;
			}
		}
	}
	std::sort(p99s.begin(), p99s.end());
	int settled_idx = std::min(n - 1, std::max(0, static_cast<int>(300.0 / std::max(p_sample_interval, 0.1))));
	Dictionary settled = p_samples[settled_idx];

	auto triple = [&](const String &key) -> Array {
		Array a;
		a.push_back(first.get(key, 0));
		a.push_back(settled.get(key, 0));
		a.push_back(last.get(key, 0));
		return a;
	};

	Dictionary summary;
	summary["minutes"] = snap_val(finite_or(p_elapsed_sec) / 60.0, 0.1);
	summary["samples"] = n;
	summary["frames"] = all_frames;
	summary["over16_pct"] = snap_val(100.0 * static_cast<double>(over16) / static_cast<double>(std::max<int64_t>(all_frames, 1)), 0.01);
	summary["over33"] = over33;
	summary["p99_median"] = p99s[static_cast<size_t>(p99s.size() / 2)];
	summary["worst"] = worst_all;
	summary["static_mb"] = triple("static_mb");
	summary["video_mb"] = triple("video_mb");
	summary["objects"] = triple("objects");
	summary["nodes"] = triple("nodes");
	summary["orphans"] = last.get("orphans", 0);
	summary["gaps"] = last.get("gaps", 0);
	summary["resyncs"] = last.get("resyncs", 0);
	summary["full_resyncs"] = last.get("full_resyncs", 0);
	summary["ups_min"] = has_ups ? ups_min : 0.0;
	summary["builds"] = p_builds;
	summary["built_seen"] = p_builds_seen;
	summary["mined_seen"] = p_mines_seen;
	return summary;
}

// --- LodDump ------------------------------------------------------------------------------------

double DebugProbesNative::lod_chunk_allowed(const Vector2i &p_c, const Vector3 &p_camera,
		double p_per_tile, double p_flat, int p_chunk_size, double p_lod_height) const {
	if (std::isfinite(p_flat) && p_flat >= 0.0) {
		return p_flat;
	}
	if (!std::isfinite(p_per_tile) || p_per_tile < 0.0) {
		return 0.0;
	}
	double sz = static_cast<double>(p_chunk_size);
	double x0 = static_cast<double>(p_c.x) * sz;
	double z0 = static_cast<double>(p_c.y) * sz;
	double dx = std::max(std::max(x0 - p_camera.x, p_camera.x - (x0 + sz)), 0.0);
	double dz = std::max(std::max(z0 - p_camera.z, p_camera.z - (z0 + sz)), 0.0);
	double dy = p_camera.y > 0.0 ? std::max(p_camera.y - p_lod_height, 0.0) : -p_camera.y;
	return std::sqrt(dx * dx + dy * dy + dz * dz) * p_per_tile;
}

Array DebugProbesNative::lod_collect_chunks(const Array &p_keys, const Vector2i &p_focus_chunk,
		const Vector2i &p_cam_chunk, int p_radius) const {
	std::vector<Vector2i> out_vec;
	out_vec.reserve(static_cast<size_t>(p_keys.size()));
	for (int i = 0; i < p_keys.size(); ++i) {
		if (p_keys[i].get_type() != Variant::VECTOR2I) {
			continue;
		}
		Vector2i c = p_keys[i];
		int df = std::max(std::abs(c.x - p_focus_chunk.x), std::abs(c.y - p_focus_chunk.y));
		int dc = std::max(std::abs(c.x - p_cam_chunk.x), std::abs(c.y - p_cam_chunk.y));
		if (df <= p_radius || dc <= p_radius) {
			out_vec.push_back(c);
		}
	}
	std::sort(out_vec.begin(), out_vec.end(), [&](const Vector2i &a, const Vector2i &b) {
		Vector2i da_v = a - p_focus_chunk;
		Vector2i db_v = b - p_focus_chunk;
		int64_t da = static_cast<int64_t>(da_v.x) * da_v.x + static_cast<int64_t>(da_v.y) * da_v.y;
		int64_t db = static_cast<int64_t>(db_v.x) * db_v.x + static_cast<int64_t>(db_v.y) * db_v.y;
		if (da != db) {
			return da < db;
		}
		if (a.y != b.y) {
			return a.y < b.y;
		}
		return a.x < b.x;
	});
	Array out;
	for (const Vector2i &c : out_vec) {
		out.push_back(c);
	}
	return out;
}

String DebugProbesNative::lod_key_label(const Variant &p_key, const Dictionary &p_mesh_names) const {
	if (p_key.get_type() == Variant::OBJECT) {
		Object *obj = p_key;
		Mesh *m = Object::cast_to<Mesh>(obj);
		if (m != nullptr) {
			if (p_mesh_names.has(p_key)) {
				return String(p_mesh_names[p_key]);
			}
			String rname = m->get_name();
			return !rname.is_empty() ? rname : ("mesh#" + String::num_int64(static_cast<int64_t>(m->get_instance_id())));
		}
	}
	if (p_key.get_type() == Variant::ARRAY) {
		Array arr = p_key;
		String head = !arr.is_empty() ? lod_key_label(arr[0], p_mesh_names) : String("empty");
		PackedStringArray tail;
		for (int i = 1; i < arr.size(); ++i) {
			tail.push_back(String(arr[i]));
		}
		return head + "[" + String(",").join(tail) + "]";
	}
	return String(p_key);
}

PackedStringArray DebugProbesNative::lod_node_anomalies(bool p_is_flat_belt, bool p_is_belt_part,
		bool p_far_far, bool p_mmi_visible, bool p_has_fade, double p_fade_val, bool p_rs_fade_mismatch,
		bool p_stuck_fade, bool p_zero_inst, bool p_null_mesh, bool p_empty_surf, bool p_mesh_mismatch,
		bool p_bad_xform, bool p_aabb_finite, bool p_far_hides) const {
	PackedStringArray tags;
	bool intentional_hidden = p_far_far || p_is_flat_belt || p_is_belt_part;
	if (!p_mmi_visible && !intentional_hidden) {
		tags.push_back("HIDDEN");
	}
	if (p_has_fade && finite_or(p_fade_val, 1.0) < 0.999) {
		tags.push_back("FADE_LOW");
	}
	if (p_rs_fade_mismatch) {
		tags.push_back("RS_FADE_MISMATCH");
	}
	if (p_stuck_fade) {
		tags.push_back("STUCK_FADE");
	}
	if (p_zero_inst) {
		tags.push_back("ZERO_INST");
	}
	if (p_null_mesh) {
		tags.push_back("NULL_MESH");
	} else if (p_empty_surf) {
		tags.push_back("EMPTY_SURF");
	}
	if (p_mesh_mismatch) {
		tags.push_back("MESH_MISMATCH");
	}
	if (p_bad_xform) {
		tags.push_back("BAD_XFORM");
	}
	if (!p_aabb_finite) {
		tags.push_back("BAD_AABB");
	}
	if (!p_far_far && p_far_hides) {
		tags.push_back("FAR_HIDES_NEAR");
	}
	return tags;
}

String DebugProbesNative::lod_format_protos(const Dictionary &p_proto_counts) const {
	if (p_proto_counts.is_empty()) {
		return "";
	}
	Array keys = p_proto_counts.keys();
	std::vector<String> skeys;
	skeys.reserve(static_cast<size_t>(keys.size()));
	for (int i = 0; i < keys.size(); ++i) {
		skeys.push_back(String(keys[i]));
	}
	std::sort(skeys.begin(), skeys.end(), [](const String &a, const String &b) { return a < b; });
	PackedStringArray parts;
	for (const String &k : skeys) {
		parts.push_back(k + String("=") + String::num_int64(static_cast<int64_t>(p_proto_counts[k])));
	}
	return "  PROTOS: " + String(" ").join(parts);
}

Dictionary DebugProbesNative::lod_format_summary(const String &p_out_path, bool p_ok, int p_chunks_count,
		const Vector2i &p_focus_chunk, const Vector2i &p_cam_chunk, double p_lod_threshold,
		double p_lod_bias, double p_distance_scale, int64_t p_level_gen, int64_t p_gen,
		const Array &p_anomaly_lines, const Array &p_watch_lines, const String &p_text) const {
	PackedStringArray sum_lines;
	sum_lines.push_back(vformat("LOD dump -> %s (%d chunks, %d anomalies)",
			p_out_path, p_chunks_count, p_anomaly_lines.size()));
	sum_lines.push_back(vformat("focus_chunk=%s cam_chunk=%s lod_threshold=%.2f lod_bias=%.2f distance_scale=%.2f gen=%d/%d",
			Variant(p_focus_chunk).stringify(), Variant(p_cam_chunk).stringify(),
			p_lod_threshold, p_lod_bias, p_distance_scale, p_level_gen, p_gen));
	if (p_anomaly_lines.is_empty()) {
		sum_lines.push_back("Anomalies: none");
	} else {
		int cap = std::min(20, static_cast<int>(p_anomaly_lines.size()));
		sum_lines.push_back(vformat("Anomalies (first %d of %d):", cap, p_anomaly_lines.size()));
		for (int i = 0; i < cap; ++i) {
			sum_lines.push_back("  " + String(p_anomaly_lines[i]));
		}
	}
	if (!p_watch_lines.is_empty()) {
		sum_lines.push_back("Watched large buildings:");
		for (int i = 0; i < p_watch_lines.size(); ++i) {
			sum_lines.push_back("  " + String(p_watch_lines[i]));
		}
	}
	if (!p_ok) {
		sum_lines.push_back("WARNING: failed to write " + p_out_path);
	}
	Dictionary out;
	out["ok"] = p_ok;
	out["path"] = p_out_path;
	out["chunks"] = p_chunks_count;
	out["anomalies"] = p_anomaly_lines.size();
	out["summary"] = String("\n").join(sum_lines);
	out["text"] = p_text;
	return out;
}

// --- UpdateOverlay ------------------------------------------------------------------------------

int DebugProbesNative::update_guess_dir(const Vector2i &p_tile_size, const Vector2 &p_pos) const {
	if ((p_tile_size.x & 1) == (p_tile_size.y & 1)) {
		return 0;
	}
	bool centred = std::fabs(fposmod_safe(p_pos.x, 1.0) - 0.5) < 0.25;
	return (centred == ((p_tile_size.x & 1) == 1)) ? 0 : 4;
}

Vector2 DebugProbesNative::update_lane_point(const Array &p_g, int p_pos) const {
	if (p_g.size() < 7) {
		return Vector2();
	}
	Vector2 p0(static_cast<real_t>(static_cast<double>(p_g[0])), static_cast<real_t>(static_cast<double>(p_g[1])));
	Vector2 pm(static_cast<real_t>(static_cast<double>(p_g[2])), static_cast<real_t>(static_cast<double>(p_g[3])));
	Vector2 p1(static_cast<real_t>(static_cast<double>(p_g[4])), static_cast<real_t>(static_cast<double>(p_g[5])));
	double len = std::max(finite_or(static_cast<double>(p_g[6]), 1.0), 1.0);
	double f = clamp_d(static_cast<double>(p_pos) / len, 0.0, 1.0);
	return f < 0.5 ? p0.lerp(pm, static_cast<real_t>(f * 2.0)) : pm.lerp(p1, static_cast<real_t>(f * 2.0 - 1.0));
}

Array DebugProbesNative::update_geo_of_meta(const PackedInt32Array &p_m) const {
	Array out;
	if (p_m.size() < 9) {
		out.resize(7);
		return out;
	}
	const int32_t *m = p_m.ptr();
	out.push_back(static_cast<double>(m[3]) / 256.0);
	out.push_back(static_cast<double>(m[4]) / 256.0);
	out.push_back(static_cast<double>(m[5]) / 256.0);
	out.push_back(static_cast<double>(m[6]) / 256.0);
	out.push_back(static_cast<double>(m[7]) / 256.0);
	out.push_back(static_cast<double>(m[8]) / 256.0);
	out.push_back(static_cast<double>(m[1]));
	return out;
}

Array DebugProbesNative::update_lattice_against_sim(const PackedInt64Array &p_keys,
		const PackedInt32Array &p_lattice_v, const PackedInt32Array &p_fronts) const {
	PackedInt64Array stands;
	PackedInt64Array slides;
	int64_t n = std::min<int64_t>(p_keys.size(), p_lattice_v.size());
	int64_t fn = p_fronts.size();
	const int64_t *kptr = p_keys.ptr();
	const int32_t *lvptr = p_lattice_v.ptr();
	const int32_t *fptr = p_fronts.ptr();
	for (int64_t q = 0; q < n; ++q) {
		if (q * 3 + 3 > fn) {
			break;
		}
		int32_t lv = lvptr[q];
		if (lv < 0 || fptr[q * 3] < 0) {
			continue;
		}
		int32_t sv = fptr[q * 3 + 1];
		if (lv == 0 && sv > 0) {
			stands.push_back(kptr[q]);
		} else if (lv > 0 && sv == 0) {
			slides.push_back(kptr[q]);
		}
	}
	Array out;
	out.push_back(stands);
	out.push_back(slides);
	return out;
}

PackedFloat32Array DebugProbesNative::update_append_still(PackedFloat32Array p_out, const Vector2 &p_c,
		const Vector2 &p_size, double p_angle, double p_line, const Color &p_col, double p_born) const {
	int64_t old_sz = p_out.size();
	p_out.resize(old_sz + 11);
	float *dst = p_out.ptrw() + old_sz;
	dst[0] = p_c.x;
	dst[1] = p_c.y;
	dst[2] = p_size.x;
	dst[3] = p_size.y;
	dst[4] = static_cast<float>(finite_or(p_angle));
	dst[5] = static_cast<float>(finite_or(p_line));
	dst[6] = p_col.r;
	dst[7] = p_col.g;
	dst[8] = p_col.b;
	dst[9] = p_col.a;
	dst[10] = static_cast<float>(finite_or(p_born, -1.0));
	return p_out;
}

PackedFloat32Array DebugProbesNative::update_append_still_lane(PackedFloat32Array p_out,
		const Array &p_g, const Color &p_col, double p_born, double p_width) const {
	if (p_g.size() < 6) {
		return p_out;
	}
	Vector2 p0(static_cast<real_t>(static_cast<double>(p_g[0])), static_cast<real_t>(static_cast<double>(p_g[1])));
	Vector2 pm(static_cast<real_t>(static_cast<double>(p_g[2])), static_cast<real_t>(static_cast<double>(p_g[3])));
	Vector2 p1(static_cast<real_t>(static_cast<double>(p_g[4])), static_cast<real_t>(static_cast<double>(p_g[5])));
	bool split = pm.distance_to((p0 + p1) * 0.5f) > 0.05f;
	auto add_seg = [&](const Vector2 &a, const Vector2 &b) {
		Vector2 d = b - a;
		double len = std::max(static_cast<double>(d.length()), 0.1);
		double ang = std::atan2(static_cast<double>(d.y), static_cast<double>(d.x));
		p_out = update_append_still(p_out, (a + b) * 0.5f, Vector2(static_cast<real_t>(len), static_cast<real_t>(p_width)),
				ang, 0.0, p_col, p_born);
	};
	if (split) {
		add_seg(p0, pm);
		add_seg(pm, p1);
	} else {
		add_seg(p0, p1);
	}
	return p_out;
}

PackedFloat32Array DebugProbesNative::update_build_still_buffer(const PackedFloat32Array &p_out, double p_lift) const {
	int64_t n = p_out.size() / 11;
	PackedFloat32Array buf;
	buf.resize(n * 20);
	if (n <= 0) {
		return buf;
	}
	const float *src = p_out.ptr();
	float *dst = buf.ptrw();
	std::memset(dst, 0, static_cast<size_t>(n * 20) * sizeof(float));
	float lift = static_cast<float>(finite_or(p_lift, 0.06));
	for (int64_t i = 0; i < n; ++i) {
		int64_t o = i * 11;
		int64_t b = i * 20;
		float w = src[o + 2];
		float d = src[o + 3];
		double ang = finite_or(static_cast<double>(src[o + 4]));
		float ca = static_cast<float>(std::cos(ang));
		float sa = static_cast<float>(std::sin(ang));
		dst[b] = ca * w;
		dst[b + 2] = -sa * d;
		dst[b + 3] = src[o];
		dst[b + 5] = 1.0f;
		dst[b + 7] = lift;
		dst[b + 8] = sa * w;
		dst[b + 10] = ca * d;
		dst[b + 11] = src[o + 1];
		dst[b + 12] = src[o + 6];
		dst[b + 13] = src[o + 7];
		dst[b + 14] = src[o + 8];
		dst[b + 15] = src[o + 9];
		dst[b + 16] = src[o + 10];
		dst[b + 17] = w;
		dst[b + 18] = d;
		dst[b + 19] = src[o + 5];
	}
	return buf;
}

Dictionary DebugProbesNative::update_drain_layer(const Ref<MultiMesh> &p_mm, const PackedFloat32Array &p_queue,
		PackedFloat32Array p_mirror, int p_used, int p_next, double p_t, double p_lift,
		int p_cap, int p_writes_per_frame) const {
	Dictionary out;
	int cap = std::max(1, p_cap);
	int64_t avail = p_queue.size() / 6;
	int64_t n = std::min<int64_t>(avail, std::max(0, p_writes_per_frame));
	if (n <= 0) {
		out["count"] = 0;
		out["used"] = p_used;
		out["next"] = p_next;
		out["queue"] = p_queue;
		out["mirror"] = p_mirror;
		return out;
	}
	int used = p_used;
	int next = clamp_i(p_next, 0, cap - 1);
	if (p_mirror.size() < cap * 7) {
		p_mirror.resize(cap * 7);
	}
	const float *q = p_queue.ptr();
	float *m = p_mirror.ptrw();
	float tf = static_cast<float>(finite_or(p_t));
	float lift = static_cast<float>(finite_or(p_lift, 0.06));
	for (int64_t j = 0; j < n; ++j) {
		int64_t o = j * 6;
		int i = next;
		float cx = q[o];
		float cz = q[o + 1];
		float w = q[o + 2];
		float d = q[o + 3];
		double a = finite_or(static_cast<double>(q[o + 4]));
		float line = q[o + 5];
		if (p_mm.is_valid()) {
			float ca = static_cast<float>(std::cos(a));
			float sa = static_cast<float>(std::sin(a));
			Basis basis(Vector3(ca * w, 0.0f, sa * w), Vector3(0.0f, 1.0f, 0.0f), Vector3(-sa * d, 0.0f, ca * d));
			p_mm->set_instance_transform(i, Transform3D(basis, Vector3(cx, lift, cz)));
			p_mm->set_instance_custom_data(i, Color(tf, w, d, line));
		}
		int64_t mo = static_cast<int64_t>(i) * 7;
		for (int k = 0; k < 6; ++k) {
			m[mo + k] = q[o + k];
		}
		m[mo + 6] = tf;
		next = (i + 1) % cap;
		used = std::min(used + 1, cap);
	}
	if (p_mm.is_valid()) {
		p_mm->set_visible_instance_count(used);
	}
	out["count"] = n;
	out["used"] = used;
	out["next"] = next;
	out["queue"] = p_queue.slice(n * 6);
	out["mirror"] = p_mirror;
	return out;
}

String DebugProbesNative::update_legend_line(const String &p_id, const String &p_part, const Dictionary &p_stats,
		const Dictionary &p_counts, const Dictionary &p_lane_names, double p_held_sec,
		const String &p_kind_name, int64_t p_rate) const {
	if (p_id == "lanes") {
		Dictionary n = p_stats.has("lanes") ? Dictionary(p_stats["lanes"]) : Dictionary();
		String pname = p_lane_names.has(p_part) ? String(p_lane_names[p_part]) : p_part;
		return pname + ": " + String::num_int64(static_cast<int64_t>(n.get(p_part, 0)));
	}
	if (p_id == "frozen") {
		Array f = p_stats.has("frozen") ? Array(p_stats["frozen"]) : Array();
		int64_t f0 = f.size() > 0 ? static_cast<int64_t>(f[0]) : 0;
		int64_t f1 = f.size() > 1 ? static_cast<int64_t>(f[1]) : 0;
		int64_t f2 = f.size() > 2 ? static_cast<int64_t>(f[2]) : 0;
		if (p_part == "stands") {
			return vformat("Lattice standing, simulation moving: %d (%d for over %.1f s)", f0, f1, p_held_sec);
		}
		return "Lattice sliding, simulation standing: " + String::num_int64(f2);
	}
	if (p_id == "sub") {
		Array s = p_stats.has("sub") ? Array(p_stats["sub"]) : Array();
		int64_t s0 = s.size() > 0 ? static_cast<int64_t>(s[0]) : 0;
		int64_t s1 = s.size() > 1 ? static_cast<int64_t>(s[1]) : 0;
		int64_t s2 = s.size() > 2 ? static_cast<int64_t>(s[2]) : 0;
		return vformat("Subscription: %d chunks asked, %d on their way, %d still to come", s0, s1, s2);
	}
	return p_kind_name + String("  ") + String::num_int64(p_rate) + "/s";
}

// --- DebugMenu ----------------------------------------------------------------------------------

String DebugProbesNative::clock_text(double p_daytime) const {
	double wrapped = fposmod_safe(finite_or(p_daytime) * 24.0 + 12.0, 24.0);
	int minutes = static_cast<int>(std::round(wrapped * 60.0)) % (24 * 60);
	if (minutes < 0) {
		minutes += 24 * 60;
	}
	return vformat("%02d:%02d", minutes / 60, minutes % 60);
}

double DebugProbesNative::slider_of(double p_daytime) const {
	return fposmod_safe(finite_or(p_daytime) + 0.5, 1.0);
}

double DebugProbesNative::daytime_of(double p_slider) const {
	return fposmod_safe(finite_or(p_slider) + 0.5, 1.0);
}

String DebugProbesNative::menu_num_str(double p_v) const {
	double s = snap_val(finite_or(p_v), 0.001);
	return Variant(s).stringify().trim_suffix(".0");
}

String DebugProbesNative::fs_fmt(double p_v) const {
	double v = finite_or(p_v);
	double r = std::round(v);
	if (std::fabs(v - r) <= 1e-5) {
		return String::num_int64(static_cast<int64_t>(r));
	}
	return fmt_fixed(v, 2);
}

String DebugProbesNative::report_value(const Dictionary &p_r, const String &p_key) const {
	if (!p_r.has(p_key)) {
		return "-";
	}
	Variant v = p_r[p_key];
	bool is_num = v.get_type() == Variant::FLOAT || v.get_type() == Variant::INT;
	if (is_num && static_cast<double>(v) < 0.0) {
		return "-";
	}
	if (p_key == "primitives_p50") {
		return fmt_big_int(static_cast<int64_t>(v));
	}
	if (v.get_type() == Variant::FLOAT) {
		double fv = finite_or(static_cast<double>(v));
		if (fv == std::floor(fv) && std::fabs(fv) < 1e9) {
			return String::num_int64(static_cast<int64_t>(fv));
		}
		return Variant(snap_val(fv, 0.01)).stringify();
	}
	return String(v);
}

String DebugProbesNative::report_change(const Dictionary &p_r, const Dictionary &p_prev, const String &p_key) const {
	if (!p_r.has(p_key) || !p_prev.has(p_key)) {
		return "";
	}
	Variant vr = p_r[p_key];
	Variant vp = p_prev[p_key];
	bool r_num = vr.get_type() == Variant::FLOAT || vr.get_type() == Variant::INT;
	bool p_num = vp.get_type() == Variant::FLOAT || vp.get_type() == Variant::INT;
	if (!r_num || !p_num) {
		return "";
	}
	double a = static_cast<double>(vp);
	double b = static_cast<double>(vr);
	if (!std::isfinite(a) || !std::isfinite(b) || a < 0.0 || b < 0.0) {
		return "";
	}
	if (std::fabs(a) < 0.0001) {
		if (b > a) {
			return "+" + Variant(snap_val(b - a, 0.01)).stringify();
		}
		if (b < a) {
			return Variant(snap_val(b - a, 0.01)).stringify();
		}
		return "same";
	}
	double pct_val = (b - a) / std::fabs(a) * 100.0;
	return std::fabs(pct_val) >= 0.05 ? fmt_signed_pct(pct_val) : String("same");
}

int DebugProbesNative::report_better(const Dictionary &p_r, const Dictionary &p_prev,
		const String &p_key, bool p_lower_better) const {
	if (p_prev.is_empty() || !p_r.has(p_key) || !p_prev.has(p_key)) {
		return 0;
	}
	Variant vr = p_r[p_key];
	Variant vp = p_prev[p_key];
	bool r_num = vr.get_type() == Variant::FLOAT || vr.get_type() == Variant::INT;
	bool p_num = vp.get_type() == Variant::FLOAT || vp.get_type() == Variant::INT;
	if (!r_num || !p_num) {
		return 0;
	}
	double a = static_cast<double>(vp);
	double b = static_cast<double>(vr);
	if (!std::isfinite(a) || !std::isfinite(b) || a < 0.0 || b < 0.0) {
		return 0;
	}
	if (std::fabs(b - a) <= std::max(std::fabs(a) * 0.02, 0.0001)) {
		return 0;
	}
	return ((b < a) == p_lower_better) ? 1 : -1;
}

String DebugProbesNative::setup_text(const Dictionary &p_report) const {
	Dictionary s = (p_report.has("setup") && p_report["setup"].get_type() == Variant::DICTIONARY)
			? Dictionary(p_report["setup"]) : Dictionary();
	int64_t fps_cap = static_cast<int64_t>(s.get("fps_cap", 0));
	PackedStringArray lines;
	lines.push_back(vformat(
			"Zenith %s, graphics preset %s, look %s, %s at render scale %s; shadows %s, level of detail %s, view %s chunks, entities %s tiles; vsync %s, fps cap %s, Hold 60 UPS %s",
			String(s.get("version", "?")), String(s.get("preset", "?")), String(s.get("look", "?")),
			String(s.get("resolution", "?")), String(s.get("render_scale", "?")),
			String(s.get("shadows", "?")), String(s.get("lod", "?")),
			String(s.get("view_radius", "?")), String(s.get("entity_radius", "?")),
			bool(s.get("vsync", false)) ? "on" : "off",
			fps_cap > 0 ? String::num_int64(fps_cap) : String("none"),
			bool(s.get("hold_60_ups", false)) ? "on" : "off"));
	if (bool(s.get("render_thread", false))) {
		lines.push_back("GPU and render CPU times not measured: the renderer runs on a thread of its own");
	}
	if (p_report.has("bridge_modules") && p_report["bridge_modules"].get_type() == Variant::ARRAY) {
		Array bm = p_report["bridge_modules"];
		PackedStringArray parts;
		for (int i = 0; i < bm.size(); ++i) {
			Array m = bm[i];
			if (m.size() >= 2) {
				parts.push_back(String(m[0]) + " " + String(m[1]));
			}
		}
		lines.push_back("Bridge by module (ms a tick): " + String(", ").join(parts));
	}
	if (String(p_report.get("bridge_note", "")) != "") {
		lines.push_back("Bridge per tick: " + String(p_report["bridge_note"]));
	}
	if (p_report.has("budget")) {
		lines.push_back("Bridge " + String(p_report["budget"]));
	}
	if (p_report.has("walked")) {
		lines.push_back("The character ran " + String(p_report["walked"]) + " tiles");
	}
	if (p_report.has("previous") && p_report["previous"].get_type() == Variant::DICTIONARY) {
		Dictionary prev = p_report["previous"];
		lines.push_back("Previous run: " + String(prev.get("when", "?")));
	}
	return String("\n").join(lines);
}

String DebugProbesNative::report_text(const Dictionary &p_report, const Array &p_report_rows) const {
	Dictionary prev = (p_report.has("previous") && p_report["previous"].get_type() == Variant::DICTIONARY)
			? Dictionary(p_report["previous"]) : Dictionary();
	PackedStringArray lines;
	lines.push_back(vformat("Zenith benchmark: %s (%s s, %s)",
			String(p_report.get("name", "?")), String(p_report.get("seconds", "?")), String(p_report.get("when", ""))));
	lines.push_back("");
	for (int i = 0; i < p_report_rows.size(); ++i) {
		Array r = p_report_rows[i];
		if (r.size() < 2) {
			continue;
		}
		String key = String(r[0]);
		if (!p_report.has(key)) {
			continue;
		}
		String line = vformat("%-28s %12s", String(r[1]), report_value(p_report, key));
		if (!prev.is_empty()) {
			line += vformat("   previous %10s  %s", report_value(prev, key), report_change(p_report, prev, key));
		}
		lines.push_back(line);
	}
	lines.push_back("");
	lines.push_back(setup_text(p_report));
	return String("\n").join(lines);
}

String DebugProbesNative::light_text(const Array &p_light_defs, const Dictionary &p_pbr_tune,
		const Array &p_live_toggles, const Array &p_live_defs, const Dictionary &p_live_vals) const {
	PackedStringArray parts;
	for (int i = 0; i < p_light_defs.size(); ++i) {
		Array l = p_light_defs[i];
		if (l.size() >= 6) {
			String key = String(l[0]);
			double v = p_pbr_tune.has(key) ? finite_or(static_cast<double>(p_pbr_tune[key]))
										   : finite_or(static_cast<double>(l[5]));
			parts.push_back(key + "=" + fmt_fixed(v, 3));
		}
	}
	double dir_v = p_pbr_tune.has("pbr_directional") ? finite_or(static_cast<double>(p_pbr_tune["pbr_directional"]), 1.0) : 1.0;
	parts.push_back("pbr_directional=" + String(dir_v > 0.5 ? "1" : "0"));
	for (int i = 0; i < p_live_toggles.size(); ++i) {
		Array t = p_live_toggles[i];
		if (!t.is_empty()) {
			String key = String(t[0]);
			double v = finite_or(static_cast<double>(p_live_vals.get(key, 0.0)));
			parts.push_back(key + "=" + String(v > 0.5 ? "1" : "0"));
		}
	}
	for (int i = 0; i < p_live_defs.size(); ++i) {
		Array l = p_live_defs[i];
		if (!l.is_empty()) {
			String key = String(l[0]);
			double v = finite_or(static_cast<double>(p_live_vals.get(key, 0.0)));
			parts.push_back(key + "=" + fmt_fixed(v, 3));
		}
	}
	return "light: " + String(" ").join(parts);
}

String DebugProbesNative::light_slider_label(double p_v, double p_default_v, bool p_has_override) const {
	return fmt_fixed(p_v, 2) + " (" + (p_has_override ? "was " : "default ") + fmt_fixed(p_default_v, 2) + ")";
}

String DebugProbesNative::live_slider_label(double p_v, double p_was_v, bool p_has_override) const {
	return fmt_fixed(p_v, 2) + " (" + (p_has_override ? "was " : "now ") + fmt_fixed(p_was_v, 2) + ")";
}

Dictionary DebugProbesNative::parse_teleport_coords(const String &p_x, const String &p_y) const {
	Dictionary out;
	String xs = p_x.strip_edges();
	String ys = p_y.strip_edges();
	if (!xs.is_valid_float() || !ys.is_valid_float()) {
		out["ok"] = false;
		out["error"] = "Teleport: enter numeric x and y coordinates";
		return out;
	}
	double tx = xs.to_float();
	double ty = ys.to_float();
	if (!std::isfinite(tx) || !std::isfinite(ty) || std::fabs(tx) > 1e6 || std::fabs(ty) > 1e6) {
		out["ok"] = false;
		out["error"] = "Teleport: coordinates must be finite and within +-1,000,000";
		return out;
	}
	out["ok"] = true;
	out["x"] = tx;
	out["y"] = ty;
	out["cmd"] = "/f3d-debug teleport " + fmt_fixed(tx, 1) + " " + fmt_fixed(ty, 1);
	return out;
}

String DebugProbesNative::format_scene_audit(const Dictionary &p_counts) const {
	PackedStringArray lines;
	lines.push_back("Scene render audit:");
	lines.push_back(vformat("MultiMeshes: %d total, %d visible (%d instances)",
			static_cast<int64_t>(p_counts.get("mmi_nodes", 0)),
			static_cast<int64_t>(p_counts.get("vis_mmis", 0)),
			static_cast<int64_t>(p_counts.get("vis_instances", 0))));
	lines.push_back(vformat("Shadow casters: %d visible (%d instances) | shadows-only: %d (%d instances)",
			static_cast<int64_t>(p_counts.get("shadow_mmis", 0)),
			static_cast<int64_t>(p_counts.get("shadow_instances", 0)),
			static_cast<int64_t>(p_counts.get("shadows_only_mmis", 0)),
			static_cast<int64_t>(p_counts.get("shadows_only_instances", 0))));
	lines.push_back(vformat("Contact rings: %d nodes (%d visible instances) | Baked AO materials: %d / %d",
			static_cast<int64_t>(p_counts.get("contact_nodes", 0)),
			static_cast<int64_t>(p_counts.get("contact_instances", 0)),
			static_cast<int64_t>(p_counts.get("baked_ao_mats", 0)),
			static_cast<int64_t>(p_counts.get("mats_seen", 0))));
	lines.push_back(vformat("Item LOD: forced=%s, belt=%s, far 3D=%s, lattice=%s",
			String(p_counts.get("forced_str", "auto")),
			String(p_counts.get("near_lod_str", "-")),
			String(p_counts.get("far_str", "all")),
			String(p_counts.get("lattice_mode", "close"))));
	return String("\n").join(lines);
}

String DebugProbesNative::format_snapshot(const Dictionary &p_data) const {
	PackedStringArray lines;
	lines.push_back(vformat("Zenith %s (%s, %s)",
			String(p_data.get("version", "?")), String(p_data.get("os", "?")), String(p_data.get("adapter", "?"))));
	lines.push_back(vformat("Bridge: connected=%s ready=%s mod=%s save=%s tick=%d newest=%d rate=%d relay=%s",
			String(p_data.get("connected", "false")), String(p_data.get("world_ready", "false")),
			String(p_data.get("mod_version", "-")), String(p_data.get("save_id", "-")),
			static_cast<int64_t>(p_data.get("server_tick", 0)), static_cast<int64_t>(p_data.get("newest_tick", 0)),
			static_cast<int64_t>(p_data.get("update_rate", 0)), String(p_data.get("via_relay", "false"))));
	lines.push_back(vformat("Net: packets=%d bytes=%d gaps=%d resyncs=%d full=%d dg=%d lost=%d unnumbered=%d",
			static_cast<int64_t>(p_data.get("packets", 0)), static_cast<int64_t>(p_data.get("bytes", 0)),
			static_cast<int64_t>(p_data.get("gaps", 0)), static_cast<int64_t>(p_data.get("resyncs", 0)),
			static_cast<int64_t>(p_data.get("full_resyncs", 0)), static_cast<int64_t>(p_data.get("datagrams", 0)),
			static_cast<int64_t>(p_data.get("lost", 0)), static_cast<int64_t>(p_data.get("unnumbered", 0))));
	if (p_data.has("wb") && p_data["wb"].get_type() == Variant::DICTIONARY) {
		Dictionary wb = p_data["wb"];
		if (!wb.is_empty()) {
			lines.push_back(vformat("Budget: b=%s avg=%s max=%s over=%s q=%s",
					String(wb.get("b", "?")), String(wb.get("avg", "?")), String(wb.get("max", "?")),
					String(wb.get("over", "?")), String(wb.get("q", "?"))));
		}
	}
	if (bool(p_data.get("pos_ok", false))) {
		lines.push_back(vformat("Pos: %.1f, %.1f (%s)",
				finite_or(static_cast<double>(p_data.get("pos_x", 0.0))),
				finite_or(static_cast<double>(p_data.get("pos_y", 0.0))),
				String(p_data.get("pos_s", ""))));
	}
	double fps = finite_or(static_cast<double>(p_data.get("fps", 0.0)));
	lines.push_back(vformat("Render: %d fps (%.1f ms) | draws=%d tris=%s objects=%d vmem=%.0f MB",
			static_cast<int64_t>(fps), 1000.0 / std::max(fps, 1.0),
			static_cast<int64_t>(p_data.get("draws", 0)),
			fmt_big_int(static_cast<int64_t>(p_data.get("tris", 0))),
			static_cast<int64_t>(p_data.get("objects", 0)),
			finite_or(static_cast<double>(p_data.get("vmem_mb", 0.0)))));
	lines.push_back(vformat("Render opts: forced_lod=%s item_models=%s geom_lod=%s shadow_proxy=%s far_3d=%s far_pbr=%s far_var=%s lattice=%s stand_ins=%s far_coarse=%s",
			String(p_data.get("forced_lod", "auto")), String(p_data.get("item_models", "false")),
			String(p_data.get("geom_lod", "false")), String(p_data.get("shadow_proxy", "false")),
			String(p_data.get("far_3d", "0")), String(p_data.get("far_pbr", "false")),
			String(p_data.get("far_var", "false")), String(p_data.get("lattice", "close")),
			String(p_data.get("stand_ins", "false")), String(p_data.get("far_coarse", "false"))));
	if (bool(p_data.get("has_world", false))) {
		lines.push_back(vformat("World: chunks=%d/%d entities=%d %s",
				static_cast<int64_t>(p_data.get("loaded_chunks", 0)),
				static_cast<int64_t>(p_data.get("total_chunks", 0)),
				static_cast<int64_t>(p_data.get("entities", 0)),
				String(p_data.get("fc_str", ""))));
		lines.push_back(vformat("Counts: belt_items=%s ground_items=%s movers=%s",
				String(p_data.get("belt_items_cnt", "-")),
				String(p_data.get("ground_items_cnt", "-")),
				String(p_data.get("movers_cnt", "-"))));
	}
	String pt = String(p_data.get("profiler_text", ""));
	if (!pt.is_empty()) {
		lines.push_back("Profiler:\n" + pt);
	}
	lines.push_back(String(p_data.get("light_text", "")));
	String holds = String(p_data.get("perf_holds", ""));
	if (!holds.is_empty()) {
		lines.push_back(vformat("PerfLog (%d):\n%s",
				static_cast<int64_t>(p_data.get("perf_count", 0)), holds));
	} else {
		lines.push_back("PerfLog: none");
	}
	return String("\n").join(lines);
}

void DebugProbesNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("ring_reset", "capacity"), &DebugProbesNative::ring_reset, DEFVAL(DEFAULT_RING_FRAMES));
	ClassDB::bind_method(D_METHOD("ring_push", "ms"), &DebugProbesNative::ring_push);
	ClassDB::bind_method(D_METHOD("ring_size"), &DebugProbesNative::ring_size);
	ClassDB::bind_method(D_METHOD("ring_at"), &DebugProbesNative::ring_at);
	ClassDB::bind_method(D_METHOD("ring_plot_data", "width", "height", "scale_ms"), &DebugProbesNative::ring_plot_data);
	ClassDB::bind_method(D_METHOD("ring_histogram", "edges_ms"), &DebugProbesNative::ring_histogram);
	ClassDB::bind_method(D_METHOD("classify_frame_spike", "ms"), &DebugProbesNative::classify_frame_spike);

	ClassDB::bind_method(D_METHOD("pct", "values", "q"), &DebugProbesNative::pct);
	ClassDB::bind_method(D_METHOD("pct_floor", "values", "q"), &DebugProbesNative::pct_floor);
	ClassDB::bind_method(D_METHOD("sort_top_counts", "counts", "limit"), &DebugProbesNative::sort_top_counts);

	ClassDB::bind_method(D_METHOD("format_big", "n"), &DebugProbesNative::format_big);
	ClassDB::bind_method(D_METHOD("addon_id_of", "node_name"), &DebugProbesNative::addon_id_of);
	ClassDB::bind_method(D_METHOD("spike_arg_ms", "args", "default_ms"), &DebugProbesNative::spike_arg_ms, DEFVAL(SPIKE_DEFAULT_MS));
	ClassDB::bind_method(D_METHOD("spike_arg_path", "args", "default_path"), &DebugProbesNative::spike_arg_path, DEFVAL(String("user://debug/spikes.log")));
	ClassDB::bind_method(D_METHOD("spike_header", "threaded", "has_rd"), &DebugProbesNative::spike_header);
	ClassDB::bind_method(D_METHOD("spike_split", "end", "deferred", "pre", "post", "now", "threaded"), &DebugProbesNative::spike_split, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("spike_cam_text", "mode", "speed", "cut", "pipelines", "cpu_ms", "wall_ms"), &DebugProbesNative::spike_cam_text);
	ClassDB::bind_method(D_METHOD("spike_render_part", "rs", "stages"), &DebugProbesNative::spike_render_part);
	ClassDB::bind_method(D_METHOD("spike_deltas", "a", "b"), &DebugProbesNative::spike_deltas);
	ClassDB::bind_method(D_METHOD("spike_line", "frame_us", "scripts_us", "split", "scripts", "deltas", "nodes", "at_s", "threaded", "render", "cam", "slowest_msg"), &DebugProbesNative::spike_line);
	ClassDB::bind_method(D_METHOD("top_scripts_line", "proc_ema"), &DebugProbesNative::top_scripts_line);
	ClassDB::bind_method(D_METHOD("proc_end_frame", "proc_frame", "proc_ema", "total_ms", "has_sample", "peak_ms", "peak_cur", "peak_at", "now_usec"), &DebugProbesNative::proc_end_frame);

	ClassDB::bind_method(D_METHOD("render_stage_of", "step"), &DebugProbesNative::render_stage_of);
	ClassDB::bind_method(D_METHOD("render_stages", "gpu", "cpu"), &DebugProbesNative::render_stages);
	ClassDB::bind_method(D_METHOD("fold_render_steps", "raw_steps"), &DebugProbesNative::fold_render_steps);

	ClassDB::bind_method(D_METHOD("digitless", "name"), &DebugProbesNative::digitless);
	ClassDB::bind_method(D_METHOD("summarize_frames", "frames"), &DebugProbesNative::summarize_frames);
	ClassDB::bind_method(D_METHOD("format_windows", "frames"), &DebugProbesNative::format_windows);
	ClassDB::bind_method(D_METHOD("format_seconds", "frames"), &DebugProbesNative::format_seconds);
	ClassDB::bind_method(D_METHOD("step_medians", "frames"), &DebugProbesNative::step_medians);
	ClassDB::bind_method(D_METHOD("segments_from_marks", "marks_at_label", "start_at", "min_ms", "deep"), &DebugProbesNative::segments_from_marks);
	ClassDB::bind_method(D_METHOD("fly_step_pose", "code", "f", "delta", "fly_speed", "eye", "from", "blend_from", "yaw", "yaw_from"), &DebugProbesNative::fly_step_pose);
	ClassDB::bind_method(D_METHOD("compute_latency_stats", "lat", "load_frames", "walk_frames"), &DebugProbesNative::compute_latency_stats);

	ClassDB::bind_method(D_METHOD("soak_reset"), &DebugProbesNative::soak_reset);
	ClassDB::bind_method(D_METHOD("soak_push_frame", "frame_ms", "process_ms"), &DebugProbesNative::soak_push_frame);
	ClassDB::bind_method(D_METHOD("soak_build_sample", "snapshot"), &DebugProbesNative::soak_build_sample);
	ClassDB::bind_method(D_METHOD("soak_summarize", "samples", "elapsed_sec", "builds", "builds_seen", "mines_seen", "sample_interval"), &DebugProbesNative::soak_summarize);

	ClassDB::bind_method(D_METHOD("lod_chunk_allowed", "c", "camera", "per_tile", "flat", "chunk_size", "lod_height"), &DebugProbesNative::lod_chunk_allowed);
	ClassDB::bind_method(D_METHOD("lod_collect_chunks", "keys", "focus_chunk", "cam_chunk", "radius"), &DebugProbesNative::lod_collect_chunks);
	ClassDB::bind_method(D_METHOD("lod_key_label", "key", "mesh_names"), &DebugProbesNative::lod_key_label);
	ClassDB::bind_method(D_METHOD("lod_node_anomalies", "is_flat_belt", "is_belt_part", "far_far", "mmi_visible", "has_fade", "fade_val", "rs_fade_mismatch", "stuck_fade", "zero_inst", "null_mesh", "empty_surf", "mesh_mismatch", "bad_xform", "aabb_finite", "far_hides"), &DebugProbesNative::lod_node_anomalies);
	ClassDB::bind_method(D_METHOD("lod_format_protos", "proto_counts"), &DebugProbesNative::lod_format_protos);
	ClassDB::bind_method(D_METHOD("lod_format_summary", "out_path", "ok", "chunks_count", "focus_chunk", "cam_chunk", "lod_threshold", "lod_bias", "distance_scale", "level_gen", "gen", "anomaly_lines", "watch_lines", "text"), &DebugProbesNative::lod_format_summary);

	ClassDB::bind_method(D_METHOD("update_guess_dir", "tile_size", "pos"), &DebugProbesNative::update_guess_dir);
	ClassDB::bind_method(D_METHOD("update_lane_point", "g", "pos"), &DebugProbesNative::update_lane_point);
	ClassDB::bind_method(D_METHOD("update_geo_of_meta", "m"), &DebugProbesNative::update_geo_of_meta);
	ClassDB::bind_method(D_METHOD("update_lattice_against_sim", "keys", "lattice_v", "fronts"), &DebugProbesNative::update_lattice_against_sim);
	ClassDB::bind_method(D_METHOD("update_append_still", "out", "c", "size", "angle", "line", "col", "born"), &DebugProbesNative::update_append_still);
	ClassDB::bind_method(D_METHOD("update_append_still_lane", "out", "g", "col", "born", "width"), &DebugProbesNative::update_append_still_lane);
	ClassDB::bind_method(D_METHOD("update_build_still_buffer", "out", "lift"), &DebugProbesNative::update_build_still_buffer);
	ClassDB::bind_method(D_METHOD("update_drain_layer", "mm", "queue", "mirror", "used", "next", "t", "lift", "cap", "writes_per_frame"), &DebugProbesNative::update_drain_layer);
	ClassDB::bind_method(D_METHOD("update_legend_line", "id", "part", "stats", "counts", "lane_names", "held_sec", "kind_name", "rate"), &DebugProbesNative::update_legend_line);

	ClassDB::bind_method(D_METHOD("clock_text", "daytime"), &DebugProbesNative::clock_text);
	ClassDB::bind_method(D_METHOD("slider_of", "daytime"), &DebugProbesNative::slider_of);
	ClassDB::bind_method(D_METHOD("daytime_of", "slider"), &DebugProbesNative::daytime_of);
	ClassDB::bind_method(D_METHOD("menu_num_str", "v"), &DebugProbesNative::menu_num_str);
	ClassDB::bind_method(D_METHOD("fs_fmt", "v"), &DebugProbesNative::fs_fmt);
	ClassDB::bind_method(D_METHOD("report_value", "r", "key"), &DebugProbesNative::report_value);
	ClassDB::bind_method(D_METHOD("report_change", "r", "prev", "key"), &DebugProbesNative::report_change);
	ClassDB::bind_method(D_METHOD("report_better", "r", "prev", "key", "lower_better"), &DebugProbesNative::report_better);
	ClassDB::bind_method(D_METHOD("setup_text", "report"), &DebugProbesNative::setup_text);
	ClassDB::bind_method(D_METHOD("report_text", "report", "report_rows"), &DebugProbesNative::report_text);
	ClassDB::bind_method(D_METHOD("light_text", "light_defs", "pbr_tune", "live_toggles", "live_defs", "live_vals"), &DebugProbesNative::light_text);
	ClassDB::bind_method(D_METHOD("light_slider_label", "v", "default_v", "has_override"), &DebugProbesNative::light_slider_label);
	ClassDB::bind_method(D_METHOD("live_slider_label", "v", "was_v", "has_override"), &DebugProbesNative::live_slider_label);
	ClassDB::bind_method(D_METHOD("parse_teleport_coords", "x", "y"), &DebugProbesNative::parse_teleport_coords);
	ClassDB::bind_method(D_METHOD("format_scene_audit", "counts"), &DebugProbesNative::format_scene_audit);
	ClassDB::bind_method(D_METHOD("format_snapshot", "data"), &DebugProbesNative::format_snapshot);
}
