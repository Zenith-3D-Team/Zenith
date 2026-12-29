// SPDX-License-Identifier: GPL-3.0-or-later

#include "factorio_ui_native.h"
#include "dict_set.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/projection.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace godot {

namespace {

static constexpr double k_tau = 6.28318530717958647692;
static constexpr double k_deg2rad = 0.01745329251994329577;

static inline int safe_int(double p_v) {
	if (!std::isfinite(p_v)) {
		return 0;
	}
	if (p_v >= 2147483647.0) {
		return 2147483647;
	}
	if (p_v <= -2147483648.0) {
		return -2147483648;
	}
	return (int)p_v;
}

static inline int safe_roundi(double p_v) {
	if (!std::isfinite(p_v)) {
		return 0;
	}
	return safe_int(std::round(p_v));
}

static inline int safe_floori(double p_v) {
	if (!std::isfinite(p_v)) {
		return 0;
	}
	return safe_int(std::floor(p_v));
}

static inline int safe_ceili(double p_v) {
	if (!std::isfinite(p_v)) {
		return 0;
	}
	return safe_int(std::ceil(p_v));
}

static inline double fposmod_d(double p_x, double p_y) {
	if (!std::isfinite(p_x) || !std::isfinite(p_y) || p_y == 0.0) {
		return 0.0;
	}
	double r = std::fmod(p_x, p_y);
	if ((r < 0.0 && p_y > 0.0) || (r > 0.0 && p_y < 0.0)) {
		r += p_y;
	}
	if (r == -0.0) {
		r = 0.0;
	}
	return r;
}

static inline double wrapf_d(double p_val, double p_min, double p_max) {
	double range = p_max - p_min;
	if (!std::isfinite(p_val) || !std::isfinite(range) || range <= 0.0) {
		return p_min;
	}
	return p_val - range * std::floor((p_val - p_min) / range);
}

static inline double snapped_d(double p_val, double p_step) {
	if (!std::isfinite(p_val) || !std::isfinite(p_step) || p_step == 0.0) {
		return p_val;
	}
	return std::floor(p_val / p_step + 0.5) * p_step;
}

static inline double move_toward_d(double p_from, double p_to, double p_delta) {
	if (std::abs(p_to - p_from) <= p_delta) {
		return p_to;
	}
	return p_from + (p_to > p_from ? p_delta : -p_delta);
}

static inline double angle_diff_d(double p_from, double p_to) {
	double diff = std::fmod(p_to - p_from, k_tau);
	return std::fmod(2.0 * diff, k_tau) - diff;
}

static inline bool is_equal_approx_d(double p_a, double p_b) {
	if (p_a == p_b) {
		return true;
	}
	double tol = std::max(1e-5 * std::abs(p_a), 1e-5);
	return std::abs(p_a - p_b) < tol;
}

static inline double gd_px(double p_v, double p_ui_scale) {
	return (double)safe_roundi(p_v * p_ui_scale);
}

static String fmt_num_trimmed(double p_v) {
	if (!std::isfinite(p_v)) {
		return "0";
	}
	if (is_equal_approx_d(p_v, std::round(p_v))) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "%lld", (long long)std::llround(p_v));
		return String::utf8(buf);
	}
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%.2f", p_v);
	String s = String::utf8(buf);
	if (s.contains(".")) {
		s = s.rstrip("0").rstrip(".");
	}
	return s;
}

static String fmt_si(double p_v, const String &p_unit) {
	if (!std::isfinite(p_v)) {
		return "0 " + p_unit;
	}
	static const double k_steps[4] = { 1e12, 1e9, 1e6, 1e3 };
	static const char *const k_pfx[4] = { "T", "G", "M", "k" };
	double av = std::abs(p_v);
	for (int i = 0; i < 4; ++i) {
		if (av >= k_steps[i]) {
			return fmt_num_trimmed(p_v / k_steps[i]) + String(" ") + String::utf8(k_pfx[i]) + p_unit;
		}
	}
	return fmt_num_trimmed(p_v) + String(" ") + p_unit;
}

static String fmt_count_text(int64_t p_n) {
	char buf[64];
	if (p_n < 1000) {
		std::snprintf(buf, sizeof(buf), "%lld", (long long)p_n);
		return String::utf8(buf);
	}
	if (p_n < 10000) {
		std::snprintf(buf, sizeof(buf), "%.1fk", (double)p_n / 1000.0);
		return String::utf8(buf).replace(".0k", "k");
	}
	if (p_n < 1000000) {
		std::snprintf(buf, sizeof(buf), "%lldk", (long long)(p_n / 1000));
		return String::utf8(buf);
	}
	std::snprintf(buf, sizeof(buf), "%.1fM", (double)p_n / 1000000.0);
	return String::utf8(buf).replace(".0M", "M");
}

static String call_pretty_fn(const Callable &p_fn, const String &p_name) {
	if (p_fn.is_valid()) {
		Variant res = p_fn.call(p_name);
		return String(res);
	}
	return p_name;
}

static Vector2 closest_point_on_segment_2d(Vector2 p_p, Vector2 p_a, Vector2 p_b) {
	Vector2 ab = p_b - p_a;
	double len2 = (double)ab.x * (double)ab.x + (double)ab.y * (double)ab.y;
	if (len2 <= 1e-12) {
		return p_a;
	}
	double t = (((double)p_p.x - (double)p_a.x) * (double)ab.x + ((double)p_p.y - (double)p_a.y) * (double)ab.y) / len2;
	t = std::clamp(t, 0.0, 1.0);
	return p_a + ab * (float)t;
}

static Rect2 unproject_box_screen(const AABB &p_box, const Transform3D &p_world_xf,
		Vector3 p_holder_pos, double p_angle, const Transform3D &p_cam_global_xf,
		double p_fov_deg, double p_near, double p_far, Vector2 p_vp_size) {
	float aspect = (p_vp_size.y > 0.0f) ? (p_vp_size.x / p_vp_size.y) : 1.0f;
	Projection proj = Projection::create_perspective((float)p_fov_deg, aspect, (float)p_near, (float)p_far, false);
	Transform3D turn = p_world_xf * Transform3D(Basis(Vector3(0.0f, 1.0f, 0.0f), (float)p_angle), Vector3()) *
					   Transform3D(Basis(), p_holder_pos);
	Rect2 r;
	for (int i = 0; i < 8; ++i) {
		Vector3 pt = turn.xform(p_box.get_endpoint(i));
		Vector3 local = p_cam_global_xf.xform_inv(pt);
		Vector4 clip = proj.xform(Vector4(local.x, local.y, local.z, 1.0f));
		float w = (std::abs(clip.w) >= 1e-6f) ? clip.w : (clip.w >= 0.0f ? 1e-6f : -1e-6f);
		float ndc_x = clip.x / w;
		float ndc_y = clip.y / w;
		Vector2 at((ndc_x * 0.5f + 0.5f) * p_vp_size.x, (-ndc_y * 0.5f + 0.5f) * p_vp_size.y);
		if (i == 0) {
			r = Rect2(at, Vector2());
		} else {
			r = r.expand(at);
		}
	}
	return r;
}

static Dictionary compute_place_camera(Vector3 p_centre, double p_dist, double p_radius,
		double p_tilt_deg, double p_fov_deg, Vector2 p_vp_size, Vector2 p_pan, double p_pan_limit) {
	double up = p_tilt_deg * k_deg2rad;
	Vector3 eye = p_centre + Vector3(0.0f, (float)std::sin(up), (float)std::cos(up)) * (float)p_dist;
	Basis look = Basis::looking_at(p_centre - eye, Vector3(0.0f, 1.0f, 0.0f));
	double half_y = p_dist * std::tan(p_fov_deg * 0.5 * k_deg2rad);
	double aspect = (p_vp_size.y > 0.0f) ? ((double)p_vp_size.x / (double)p_vp_size.y) : 1.0;
	double half_x = half_y * aspect;
	Vector2 clamped_pan(
			(float)std::clamp((double)p_pan.x, -half_x * p_pan_limit, half_x * p_pan_limit),
			(float)std::clamp((double)p_pan.y, -half_y * p_pan_limit, half_y * p_pan_limit));
	eye += look.get_column(0) * clamped_pan.x + look.get_column(1) * clamped_pan.y;
	double cam_near = std::max(p_dist - p_radius * 1.5, 0.05);
	double cam_far = p_dist + p_radius * 2.0 + 50.0;
	Dictionary out;
	out["pan"] = clamped_pan;
	out["cam_transform"] = Transform3D(look, eye);
	out["cam_near"] = cam_near;
	out["cam_far"] = cam_far;
	out["shadow_dist"] = p_dist + p_radius * 3.0;
	return out;
}

} // namespace

FactorioUiNative::FactorioUiNative() {
	k_item = StringName("item");
	k_count = StringName("count");
	k_quality = StringName("quality");
	k_freshness = StringName("freshness");
	k_durability = StringName("durability");
	k_icons = StringName("icons");
	k_name = StringName("name");
	k_rect = StringName("rect");
	k_position = StringName("position");
	k_magnitude = StringName("magnitude");
	k_type = StringName("type");
	k_from = StringName("from");
	k_to = StringName("to");
	k_loc = StringName("loc");
	k_d = StringName("d");
	k_platform = StringName("platform");
	k_planet = StringName("planet");
	k_route = StringName("route");
	k_route_n = StringName("route_n");
	k_manual = StringName("manual");
	k_state = StringName("state");
	k_stop = StringName("stop");
	k_dist = StringName("dist");
	k_si = StringName("si");
	k_group = StringName("group");
	k_stops = StringName("stops");
	k_entries = StringName("entries");
	k_info = StringName("info");
	k_a = StringName("a");
	k_k = StringName("k");
	k_w = StringName("w");
	k_j = StringName("j");
	k_r = StringName("r");
	k_all = StringName("all");
}

// ============================================================================
// slot.gd
// ============================================================================

Color FactorioUiNative::slot_freshness_color(double p_f) const {
	if (!std::isfinite(p_f)) {
		p_f = 0.0;
	}
	Color red(0.9f, 0.2f, 0.15f);
	Color yellow(1.0f, 0.85f, 0.2f);
	Color green(0.35f, 0.85f, 0.3f);
	if (p_f < 0.5) {
		return red.lerp(yellow, (float)std::clamp(p_f * 2.0, 0.0, 1.0));
	}
	return yellow.lerp(green, (float)std::clamp(p_f * 2.0 - 1.0, 0.0, 1.0));
}

Color FactorioUiNative::slot_quality_color(const String &p_quality, const Color &p_fallback) const {
	if (p_quality == "uncommon") {
		return Color(0.25f, 0.82f, 0.35f);
	}
	if (p_quality == "rare") {
		return Color(0.25f, 0.58f, 1.0f);
	}
	if (p_quality == "epic") {
		return Color(0.75f, 0.3f, 0.95f);
	}
	if (p_quality == "legendary") {
		return Color(1.0f, 0.62f, 0.15f);
	}
	return p_fallback;
}

Array FactorioUiNative::slot_extra_lines(const Dictionary &p_stack, const Color &p_disabled_color) const {
	Array lines;
	String q = String(p_stack.get(k_quality, ""));
	if (!q.is_empty() && q != "normal") {
		Array entry;
		entry.append("Quality: " + q.capitalize());
		entry.append("");
		entry.append(slot_quality_color(q, p_disabled_color));
		lines.append(entry);
	}
	if (p_stack.has(k_freshness)) {
		double f = (double)p_stack[k_freshness];
		if (!std::isfinite(f)) {
			f = 0.0;
		}
		Array entry;
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Freshness: %d%%", safe_roundi(f * 100.0));
		entry.append(String::utf8(buf));
		entry.append("");
		entry.append(slot_freshness_color(f));
		lines.append(entry);
	}
	return lines;
}

int FactorioUiNative::slot_hand_left_of(const Array &p_hand_slot, const Dictionary &p_stack) const {
	int n = (p_hand_slot.size() >= 3) ? (int)p_hand_slot[2] : 0;
	int have = (int)p_stack.get(k_count, 0);
	return (n > 0 && n < have) ? (have - n) : -1;
}

PackedVector2Array FactorioUiNative::slot_pie_points(Rect2 p_rect, double p_done) const {
	Vector2 c = p_rect.get_center();
	Vector2 half = p_rect.size * 0.5f;
	double clamped = std::isfinite(p_done) ? std::clamp(p_done, 0.0, 0.9999) : 0.0;
	double end = k_tau * clamped;

	PackedVector2Array points;
	points.append(c);
	points.append(c + Vector2(0.0f, -half.y));

	Vector2 corners[4] = {
		Vector2(half.x, -half.y),
		half,
		Vector2(-half.x, half.y),
		-half
	};
	for (int i = 0; i < 4; ++i) {
		double ang = fposmod_d(std::atan2((double)corners[i].x, -(double)corners[i].y), k_tau);
		if (ang < end) {
			points.append(c + corners[i]);
		}
	}
	Vector2 along((float)std::sin(end), (float)(-std::cos(end)));
	double reach = std::min((double)half.x / std::max((double)std::abs(along.x), 0.0001),
			(double)half.y / std::max((double)std::abs(along.y), 0.0001));
	points.append(c + along * (float)reach);
	return points;
}

Array FactorioUiNative::slot_record_icon_draws(const Array &p_icons, Rect2 p_rect) const {
	Array out;
	int64_t n = std::min<int64_t>(p_icons.size(), 4);
	if (n <= 0) {
		return out;
	}
	float cell = p_rect.size.x * ((n == 1) ? 0.875f : 0.4375f);
	Vector2 origin = p_rect.position + (p_rect.size - Vector2(cell, cell) * ((n == 1) ? 1.0f : 2.0f)) * 0.5f;
	for (int64_t i = 0; i < n; ++i) {
		Variant v = p_icons[i];
		if (v.get_type() != Variant::ARRAY) {
			continue;
		}
		Array icon = v;
		if (icon.size() < 2) {
			continue;
		}
		String name = String(icon[1]);
		if (name.is_empty()) {
			continue;
		}
		Vector2 at = (n > 1) ? (origin + Vector2((float)(i % 2), (float)(i / 2)) * cell) : origin;
		Dictionary d;
		d[k_name] = name;
		d[k_rect] = Rect2(at, Vector2(cell, cell));
		out.append(d);
	}
	return out;
}

Dictionary FactorioUiNative::slot_parse_extra(const Dictionary &p_stack) const {
	Dictionary out;
	out[k_quality] = String(p_stack.get(k_quality, ""));
	double f = (double)p_stack.get(k_freshness, -1.0);
	out[k_freshness] = std::isfinite(f) ? f : -1.0;
	double d = (double)p_stack.get(k_durability, -1.0);
	out[k_durability] = std::isfinite(d) ? d : -1.0;
	Variant iv = p_stack.get(k_icons, Array());
	out[k_icons] = (iv.get_type() == Variant::ARRAY) ? Array(iv) : Array();
	return out;
}

// ============================================================================
// hud.gd
// ============================================================================

Dictionary FactorioUiNative::hud_health_state(int p_hp, int p_max_hp, double p_prev_color) const {
	int m = std::max(1, p_max_hp);
	char buf[64];
	std::snprintf(buf, sizeof(buf), "Health: %d / %d", p_hp, p_max_hp);
	double f = std::clamp((double)p_hp / (double)m, 0.0, 1.0);
	bool update_color = !std::isfinite(p_prev_color) || std::abs(f - p_prev_color) > 0.02;
	Color col(0.1f, 0.9f, 0.1f);
	if (update_color) {
		Color c0(0.9f, 0.1f, 0.1f);
		Color c1(1.0f, 0.85f, 0.1f);
		Color c2(0.1f, 0.9f, 0.1f);
		Color raw = (f < 0.5) ? c0.lerp(c1, (float)(f * 2.0)) : c1.lerp(c2, (float)(f * 2.0 - 1.0));
		col = Color((float)snapped_d(raw.r, 0.05), (float)snapped_d(raw.g, 0.05), (float)snapped_d(raw.b, 0.05));
	}
	Dictionary out;
	out["max_value"] = m;
	out["value"] = p_hp;
	out["visible"] = (p_hp > 0 && p_hp < p_max_hp);
	out["tooltip"] = String::utf8(buf);
	out["frac"] = f;
	out["update_color"] = update_color;
	out["color"] = col;
	return out;
}

Dictionary FactorioUiNative::hud_shield_state(int p_shield, int p_max_shield) const {
	char buf[64];
	std::snprintf(buf, sizeof(buf), "Shield: %d / %d", p_shield, p_max_shield);
	Dictionary out;
	out["max_value"] = std::max(1, p_max_shield);
	out["value"] = p_shield;
	out["visible"] = (p_max_shield > 0 && p_shield < p_max_shield);
	out["tooltip"] = String::utf8(buf);
	return out;
}

Dictionary FactorioUiNative::hud_energy_state(double p_now, double p_full) const {
	double safe_full = std::isfinite(p_full) ? p_full : 0.0;
	double safe_now = std::isfinite(p_now) ? p_now : 0.0;
	double denom = std::max(1.0, safe_full);
	int pct = safe_roundi(safe_now * 100.0 / denom);
	char buf[64];
	std::snprintf(buf, sizeof(buf), "Energy: %d%%", pct);
	Dictionary out;
	out["visible"] = (safe_full > 0.0 && safe_now < safe_full * 0.999);
	out["max_value"] = denom;
	out["value"] = safe_now;
	out["tooltip"] = String::utf8(buf);
	return out;
}

static String hud_short_key_impl(const String &p_k) {
	int plus = p_k.rfind("+");
	String last = p_k.substr(plus + 1);
	String prefix = p_k.substr(0, plus + 1);
	static const char *const k_map[][2] = {
		{ "QuoteLeft", "`" },
		{ "Comma", "," },
		{ "Period", "." },
		{ "Slash", "/" },
		{ "PageUp", "PgUp" },
		{ "PageDown", "PgDn" },
		{ "Equal", "=" },
		{ "Minus", "-" },
		{ "BracketLeft", "[" },
		{ "BracketRight", "]" },
		{ "Semicolon", ";" },
		{ "Apostrophe", "'" },
		{ "BackSlash", "\\" },
		{ "Backslash", "\\" },
		{ "Escape", "Esc" },
		{ "Kp Add", "Numpad +" },
		{ "Kp Subtract", "Numpad -" },
		{ "Kp Multiply", "Numpad *" },
		{ "Kp Divide", "Numpad /" },
		{ "Kp Enter", "Numpad Enter" }
	};
	for (size_t i = 0; i < sizeof(k_map) / sizeof(k_map[0]); ++i) {
		if (last == k_map[i][0]) {
			return prefix + String::utf8(k_map[i][1]);
		}
	}
	return p_k;
}

String FactorioUiNative::hud_short_key(const String &p_key) const {
	return hud_short_key_impl(p_key);
}

String FactorioUiNative::hud_short_label(const String &p_label) const {
	int cut = p_label.find(" (");
	String s = (cut > 0) ? p_label.substr(0, cut) : p_label;
	if (s.length() > 1) {
		String c1 = s.substr(1, 1);
		if (c1 == c1.to_lower()) {
			s = s.substr(0, 1).to_lower() + s.substr(1);
		}
	}
	return s;
}

bool FactorioUiNative::hud_in_a_row(const PackedStringArray &p_keys) const {
	if (p_keys.is_empty()) {
		return true;
	}
	String first = p_keys[0];
	String prefix = first.substr(0, first.rfind("+") + 1);
	for (int64_t i = 0; i < p_keys.size(); ++i) {
		char buf[16];
		std::snprintf(buf, sizeof(buf), "%d", (int)((i + 1) % 10));
		if (p_keys[i] != prefix + String::utf8(buf)) {
			return false;
		}
	}
	return true;
}

String FactorioUiNative::hud_range_text(const String &p_a, const String &p_b) const {
	if (p_a.is_empty() || p_b.is_empty()) {
		return p_a + p_b;
	}
	int pa = p_a.rfind("+");
	int pb = p_b.rfind("+");
	if (pa >= 0 && pa == pb && p_a.substr(0, pa) == p_b.substr(0, pb)) {
		return p_a + String("-") + p_b.substr(pb + 1);
	}
	return p_a + String("-") + p_b;
}

static String hud_first_key_from_map(const Dictionary &p_action_keys, const String &p_action) {
	String raw = String(p_action_keys.get(p_action, ""));
	return hud_short_key_impl(raw.get_slice(" / ", 0));
}

static PackedStringArray hud_all_keys_from_map(const Dictionary &p_action_keys, const String &p_action) {
	String raw = String(p_action_keys.get(p_action, ""));
	PackedStringArray parts = raw.split(" / ", false);
	PackedStringArray out;
	out.resize(parts.size());
	for (int64_t i = 0; i < parts.size(); ++i) {
		out.set(i, hud_short_key_impl(parts[i]));
	}
	return out;
}

static String hud_item_keys_str(const Dictionary &p_item, const Dictionary &p_action_keys,
		const FactorioUiNative *p_self) {
	if (p_item.has("k")) {
		return String(p_item["k"]);
	}
	Array actions = p_item.get("a", Array());
	if ((bool)p_item.get("r", false) && !actions.is_empty()) {
		PackedStringArray firsts;
		firsts.resize(actions.size());
		for (int64_t i = 0; i < actions.size(); ++i) {
			firsts.set(i, hud_first_key_from_map(p_action_keys, String(actions[i])));
		}
		if (p_self->hud_in_a_row(firsts)) {
			return p_self->hud_range_text(firsts[0], firsts[firsts.size() - 1]);
		}
	}
	bool take_all = (bool)p_item.get("all", false);
	std::vector<String> keys;
	std::unordered_set<std::string> seen;
	for (int64_t i = 0; i < actions.size(); ++i) {
		String act = String(actions[i]);
		if (take_all) {
			PackedStringArray list = hud_all_keys_from_map(p_action_keys, act);
			for (int64_t j = 0; j < list.size(); ++j) {
				String k = list[j];
				std::string ks = k.utf8().get_data();
				if (!k.is_empty() && !seen.count(ks)) {
					seen.insert(ks);
					keys.push_back(k);
				}
			}
		} else {
			String k = hud_first_key_from_map(p_action_keys, act);
			std::string ks = k.utf8().get_data();
			if (!k.is_empty() && !seen.count(ks)) {
				seen.insert(ks);
				keys.push_back(k);
			}
		}
	}
	String joiner = p_item.has("j") ? String(p_item["j"]) : String(" / ");
	String res;
	for (size_t i = 0; i < keys.size(); ++i) {
		if (i > 0) {
			res += joiner;
		}
		res += keys[i];
	}
	return res;
}

Dictionary FactorioUiNative::hud_format_help(const Array &p_sections, const Dictionary &p_action_keys,
		const String &p_key_hex, const String &p_caption_hex) const {
	static const String k_sep = String::utf8(" \xC2\xB7 ");
	PackedStringArray text_lines;
	PackedStringArray bb_full_lines;
	PackedStringArray bb_scroll_lines;
	Array actions_out;
	std::unordered_set<std::string> seen_actions;

	for (int64_t si = 0; si < p_sections.size(); ++si) {
		if (p_sections[si].get_type() != Variant::ARRAY) {
			continue;
		}
		Array section = p_sections[si];
		if (section.size() < 2) {
			continue;
		}
		String heading = String(section[0]);
		Array items = section[1];

		PackedStringArray plain_parts;
		PackedStringArray bb_parts;
		for (int64_t ii = 0; ii < items.size(); ++ii) {
			if (items[ii].get_type() != Variant::DICTIONARY) {
				continue;
			}
			Dictionary item = items[ii];
			Array item_actions = item.get(k_a, Array());
			for (int64_t ai = 0; ai < item_actions.size(); ++ai) {
				String act = String(item_actions[ai]);
				std::string as = act.utf8().get_data();
				if (!seen_actions.count(as)) {
					seen_actions.insert(as);
					actions_out.append(act);
				}
			}
			String keys = hud_item_keys_str(item, p_action_keys, this);
			if (keys.is_empty()) {
				continue;
			}
			String what = String(item.get(k_w, ""));
			plain_parts.append(what.is_empty() ? (keys + String(":")) : (keys + String(": ") + what));
			String esc_keys = keys.replace("[", "[lb]");
			String esc_what = what.replace("[", "[lb]");
			bb_parts.append(String("[color=#") + p_key_hex + String("]") + esc_keys + String("[/color]") +
							(what.is_empty() ? String(":") : (String(": ") + esc_what)));
		}
		if (plain_parts.is_empty()) {
			continue;
		}
		if (!heading.is_empty()) {
			text_lines.append(heading);
			String esc_heading = heading.replace("[", "[lb]");
			String bhead = String("[b][color=#") + p_caption_hex + String("]") + esc_heading + String("[/color][/b]");
			bb_full_lines.append(bhead);
			bb_scroll_lines.append(bhead);
		}
		String joined_plain = k_sep.join(plain_parts);
		String joined_bb = k_sep.join(bb_parts);
		text_lines.append(joined_plain);
		bb_full_lines.append(joined_bb);

		if (heading.is_empty()) {
			bb_parts.append(String("[color=#") + p_key_hex + String("]Wheel here[/color]: scroll"));
			bb_scroll_lines.append(k_sep.join(bb_parts));
		} else {
			bb_scroll_lines.append(joined_bb);
		}
	}

	Dictionary out;
	out["text"] = String("\n").join(text_lines);
	out["full_bbcode"] = String("\n").join(bb_full_lines);
	out["scroll_bbcode"] = String("\n").join(bb_scroll_lines);
	out["actions"] = actions_out;
	return out;
}

// ============================================================================
// space_map.gd
// ============================================================================

Dictionary FactorioUiNative::space_fit_view(const Array &p_locations, Vector2 p_size,
		double p_ui_scale, double p_planet_size) const {
	Dictionary out;
	if (p_locations.is_empty() || p_size.x <= 0.0f) {
		out["valid"] = false;
		out["view_scale"] = 0.0;
		out["view_center"] = Vector2();
		return out;
	}
	Rect2 rect;
	for (int64_t i = 0; i < p_locations.size(); ++i) {
		if (p_locations[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary loc = p_locations[i];
		Vector2 pos = loc.get(k_position, Vector2());
		rect = rect.expand(pos);
	}
	rect = rect.grow((float)(p_planet_size * 1.5));
	Vector2 pad_tl((float)gd_px(290.0, p_ui_scale), (float)gd_px(60.0, p_ui_scale));
	Vector2 pad_sum((float)gd_px(580.0, p_ui_scale), (float)gd_px(200.0, p_ui_scale));
	Rect2 area(pad_tl, p_size - pad_sum);
	if (area.size.x < p_size.x * 0.3f || area.size.y < p_size.y * 0.3f) {
		area = Rect2(Vector2(), p_size);
	}
	double vs = std::min((double)area.size.x / std::max((double)rect.size.x, 1.0),
			(double)area.size.y / std::max((double)rect.size.y, 1.0));
	Vector2 vc = rect.get_center() - (area.get_center() - p_size * 0.5f) / (float)vs;
	out["valid"] = true;
	out["view_scale"] = vs;
	out["view_center"] = vc;
	return out;
}

Vector2 FactorioUiNative::space_to_screen(Vector2 p_map_pos, Vector2 p_size,
		Vector2 p_view_center, double p_view_scale) const {
	return p_size * 0.5f + (p_map_pos - p_view_center) * (float)p_view_scale;
}

Vector2 FactorioUiNative::space_to_map(Vector2 p_screen_pos, Vector2 p_size,
		Vector2 p_view_center, double p_view_scale) const {
	return p_view_center + (p_screen_pos - p_size * 0.5f) / (float)p_view_scale;
}

double FactorioUiNative::space_planet_radius(const Dictionary &p_loc, double p_view_scale,
		double p_ui_scale, double p_planet_size) const {
	double m = (double)p_loc.get(k_magnitude, 1.0);
	if (!std::isfinite(m)) {
		m = 1.0;
	}
	String t = String(p_loc.get(k_type, ""));
	double units = p_planet_size * m * (t == "planet" ? 1.0 : 0.7);
	return std::max(units * p_view_scale * 0.5, gd_px(10.0, p_ui_scale));
}

String FactorioUiNative::space_km(int64_t p_n) const {
	int64_t av = (p_n < 0) ? -p_n : p_n;
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%lld", (long long)av);
	String digits = String::utf8(buf);
	String out;
	while (digits.length() > 3) {
		out = " " + digits.right(3) + out;
		digits = digits.left(digits.length() - 3);
	}
	return (p_n < 0 ? "-" : "") + digits + out;
}

String FactorioUiNative::space_danger_text(double p_d) const {
	if (!std::isfinite(p_d) || p_d < 0.15) {
		return "Low";
	}
	if (p_d < 0.5) {
		return "Medium";
	}
	return "High";
}

PackedVector2Array FactorioUiNative::space_route_ends(const Dictionary &p_a, const Dictionary &p_b,
		Vector2 p_size, Vector2 p_view_center, double p_view_scale, double p_ui_scale,
		double p_planet_size) const {
	PackedVector2Array out;
	if (p_a.is_empty() || p_b.is_empty()) {
		return out;
	}
	Vector2 pa = space_to_screen(Vector2(p_a.get(k_position, Vector2())), p_size, p_view_center, p_view_scale);
	Vector2 pb = space_to_screen(Vector2(p_b.get(k_position, Vector2())), p_size, p_view_center, p_view_scale);
	Vector2 dir = (pb - pa).normalized();
	float ra = (float)(space_planet_radius(p_a, p_view_scale, p_ui_scale, p_planet_size) + gd_px(6.0, p_ui_scale));
	float rb = (float)(space_planet_radius(p_b, p_view_scale, p_ui_scale, p_planet_size) + gd_px(6.0, p_ui_scale));
	out.append(pa + dir * ra);
	out.append(pb - dir * rb);
	return out;
}

PackedVector2Array FactorioUiNative::space_dashed_segments(Vector2 p_a, Vector2 p_b,
		double p_dash, double p_gap) const {
	PackedVector2Array pts;
	double length = (double)p_a.distance_to(p_b);
	if (!std::isfinite(length) || length <= 1.0 || p_dash <= 0.0 || p_dash + p_gap <= 0.0) {
		return pts;
	}
	Vector2 dir = (p_b - p_a) / (float)length;
	double step = p_dash + p_gap;
	int est = std::min(10000, (int)std::ceil(length / step) + 1);
	double t = 0.0;
	for (int iter = 0; iter < est && t < length; ++iter) {
		pts.append(p_a + dir * (float)t);
		pts.append(p_a + dir * (float)std::min(t + p_dash, length));
		t += step;
	}
	return pts;
}

Array FactorioUiNative::space_platform_spots(const Dictionary &p_platforms, const Array &p_locations,
		Vector2 p_size, Vector2 p_view_center, double p_view_scale, double p_ui_scale,
		double p_planet_size) const {
	Array out;
	if (p_view_scale <= 0.0) {
		return out;
	}
	std::unordered_map<std::string, Dictionary> loc_map;
	for (int64_t i = 0; i < p_locations.size(); ++i) {
		if (p_locations[i].get_type() == Variant::DICTIONARY) {
			Dictionary loc = p_locations[i];
			String lname = String(loc.get(k_name, ""));
			loc_map[lname.utf8().get_data()] = loc;
		}
	}

	Array raw_keys = p_platforms.keys();
	std::vector<int64_t> keys;
	keys.reserve((size_t)raw_keys.size());
	for (int64_t i = 0; i < raw_keys.size(); ++i) {
		keys.push_back((int64_t)raw_keys[i]);
	}
	std::sort(keys.begin(), keys.end());

	std::unordered_map<std::string, Array> parked;
	std::vector<std::string> parked_order;
	for (int64_t k : keys) {
		Variant pv = p_platforms[k];
		if (pv.get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary p = pv;
		if (p.has(k_to)) {
			auto ita = loc_map.find(String(p.get(k_from, "")).utf8().get_data());
			auto itb = loc_map.find(String(p.get(k_to, "")).utf8().get_data());
			if (ita == loc_map.end() || itb == loc_map.end()) {
				continue;
			}
			Vector2 pa = ita->second.get(k_position, Vector2());
			Vector2 pb = itb->second.get(k_position, Vector2());
			double frac = (double)(int64_t)p.get(k_d, 0) / 1000.0;
			Vector2 at = space_to_screen(pa.lerp(pb, (float)frac), p_size, p_view_center, p_view_scale);
			Array indices;
			indices.append(k);
			Array spot;
			spot.append(at);
			spot.append(indices);
			spot.append(true);
			out.append(spot);
		} else {
			String name = String(p.get(k_loc, ""));
			std::string ns = name.utf8().get_data();
			if (parked.find(ns) == parked.end()) {
				parked[ns] = Array();
				parked_order.push_back(ns);
			}
			parked[ns].append(k);
		}
	}
	double o = 0.625 * k_tau;
	Vector2 dir((float)std::sin(o), (float)(-std::cos(o)));
	double pad12 = gd_px(12.0, p_ui_scale);
	for (const std::string &ns : parked_order) {
		auto it = loc_map.find(ns);
		if (it == loc_map.end()) {
			continue;
		}
		const Dictionary &loc = it->second;
		double rad = space_planet_radius(loc, p_view_scale, p_ui_scale, p_planet_size);
		Vector2 at = space_to_screen(Vector2(loc.get(k_position, Vector2())), p_size, p_view_center, p_view_scale) +
					 dir * (float)(rad + pad12);
		Array spot;
		spot.append(at);
		spot.append(parked[ns]);
		spot.append(false);
		out.append(spot);
	}
	return out;
}

Dictionary FactorioUiNative::space_pick(Vector2 p_pos, const Array &p_spots, const Array &p_locations,
		const Array &p_connections, int p_selected, Vector2 p_size, Vector2 p_view_center,
		double p_view_scale, double p_ui_scale, double p_planet_size) const {
	Dictionary out;
	double hit_plat = gd_px(16.0, p_ui_scale);
	for (int64_t i = 0; i < p_spots.size(); ++i) {
		if (p_spots[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array spot = p_spots[i];
		if (spot.size() < 2) {
			continue;
		}
		Vector2 at = spot[0];
		if ((double)at.distance_to(p_pos) <= hit_plat) {
			Array list = spot[1];
			if (list.is_empty()) {
				continue;
			}
			if (list.size() > 1 && list.has(p_selected)) {
				int64_t idx = list.find(p_selected);
				int next = (int)list[(idx + 1) % list.size()];
				out[k_platform] = next;
				return out;
			}
			out[k_platform] = (int)list[0];
			return out;
		}
	}
	double pad4 = gd_px(4.0, p_ui_scale);
	std::unordered_map<std::string, Dictionary> loc_map;
	for (int64_t i = 0; i < p_locations.size(); ++i) {
		if (p_locations[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary loc = p_locations[i];
		String lname = String(loc.get(k_name, ""));
		loc_map[lname.utf8().get_data()] = loc;
		Vector2 scr = space_to_screen(Vector2(loc.get(k_position, Vector2())), p_size, p_view_center, p_view_scale);
		double rad = space_planet_radius(loc, p_view_scale, p_ui_scale, p_planet_size);
		if ((double)scr.distance_to(p_pos) <= rad + pad4) {
			out[k_planet] = lname;
			return out;
		}
	}
	double pad6 = gd_px(6.0, p_ui_scale);
	for (int64_t i = 0; i < p_connections.size(); ++i) {
		if (p_connections[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary c = p_connections[i];
		auto ita = loc_map.find(String(c.get(k_from, "")).utf8().get_data());
		auto itb = loc_map.find(String(c.get(k_to, "")).utf8().get_data());
		if (ita == loc_map.end() || itb == loc_map.end()) {
			continue;
		}
		PackedVector2Array ends = space_route_ends(ita->second, itb->second, p_size, p_view_center, p_view_scale, p_ui_scale, p_planet_size);
		if (ends.size() >= 2) {
			Vector2 closest = closest_point_on_segment_2d(p_pos, ends[0], ends[1]);
			if ((double)closest.distance_to(p_pos) <= pad6) {
				out[k_route] = (int)i;
				return out;
			}
		}
	}
	return out;
}

Dictionary FactorioUiNative::space_zoom_at(Vector2 p_at, double p_factor, Vector2 p_size,
		Vector2 p_view_center, double p_view_scale) const {
	Dictionary out;
	if (!std::isfinite(p_view_scale) || p_view_scale <= 0.0) {
		out["view_scale"] = p_view_scale;
		out["view_center"] = p_view_center;
		return out;
	}
	Vector2 before = space_to_map(p_at, p_size, p_view_center, p_view_scale);
	double next_scale = std::clamp(p_view_scale * p_factor, 0.5, 400.0);
	Vector2 after = space_to_map(p_at, p_size, p_view_center, next_scale);
	out["view_scale"] = next_scale;
	out["view_center"] = p_view_center + (before - after);
	return out;
}

// ============================================================================
// trains_window.gd
// ============================================================================

String FactorioUiNative::trains_route_text(const Dictionary &p_t, const String &p_manual_route,
		const String &p_empty_route, const String &p_arrow) const {
	if ((bool)p_t.get(k_manual, false)) {
		return p_manual_route;
	}
	int n = (int)p_t.get(k_route_n, -1);
	if (n < 0) {
		return "";
	}
	if (n == 0) {
		return p_empty_route;
	}
	Array route = p_t.get(k_route, Array());
	PackedStringArray names;
	for (int64_t i = 0; i < route.size(); ++i) {
		names.append(String(route[i]));
	}
	if (n > names.size()) {
		names.append(String::utf8("\xE2\x80\xA6"));
	}
	return p_arrow.join(names);
}

static String trains_distance_str(const Dictionary &p_t, bool p_train_distance_on,
		bool p_rich, const String &p_remark_color) {
	int d = (int)p_t.get("dist", -1);
	if (!p_train_distance_on || d < 0) {
		return "";
	}
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%d", d);
	if (p_rich) {
		return String(" [color=") + p_remark_color + String("][") + String::utf8(buf) + String("m][/color]");
	}
	return String(" [") + String::utf8(buf) + String("m]");
}

String FactorioUiNative::trains_state_text(const Dictionary &p_t, bool p_train_distance_on,
		bool p_rich, const String &p_remark_color) const {
	String state = String(p_t.get(k_state, ""));
	String stop = String(p_t.get(k_stop, ""));
	if (state == "wait_station") {
		return !stop.is_empty() ? ("Waiting at " + stop) : String("Waiting at a station");
	}
	if (state == "on_the_path" || state == "arrive_station") {
		return !stop.is_empty() ? ("Heading to " + stop + trains_distance_str(p_t, p_train_distance_on, p_rich, p_remark_color))
								: String("On the way");
	}
	if (state == "wait_signal" || state == "arrive_signal") {
		if (p_train_distance_on && !stop.is_empty()) {
			return "Heading to " + stop + trains_distance_str(p_t, p_train_distance_on, p_rich, p_remark_color);
		}
		return "Waiting at a signal";
	}
	if (state == "no_schedule") {
		return "No schedule";
	}
	if (state == "no_path") {
		return !stop.is_empty() ? ("No path to " + stop) : String("No path");
	}
	if (state == "destination_full") {
		return !stop.is_empty() ? ("Destination full " + stop) : String("Destination full");
	}
	if (state == "manual_control") {
		return "Manually driving";
	}
	if (state == "manual_control_stop") {
		return "Manually stopped";
	}
	return state.replace("_", " ").capitalize();
}

Array FactorioUiNative::trains_filter(const Array &p_trains, int p_si, const String &p_search,
		bool p_factorio_lists, bool p_train_distance_on) const {
	static const String k_empty_route = "[Empty]";
	static const String k_manual_route = "Manual mode";
	static const String k_arrow = String::utf8(" \xE2\x86\x92 ");
	Array out;
	for (int64_t i = 0; i < p_trains.size(); ++i) {
		if (p_trains[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary t = p_trains[i];
		int tsi = (int)t.get(k_si, 0);
		if (p_si != 0 && tsi != p_si && tsi != 0) {
			continue;
		}
		if (!p_search.is_empty()) {
			String stop = String(t.get(k_stop, "")).to_lower();
			String group = String(t.get(k_group, "")).to_lower();
			String stxt = trains_state_text(t, p_train_distance_on, false, "").to_lower();
			bool match = stop.contains(p_search) || group.contains(p_search) || stxt.contains(p_search);
			if (!match && p_factorio_lists) {
				String rtxt = trains_route_text(t, k_manual_route, k_empty_route, k_arrow).to_lower();
				match = rtxt.contains(p_search);
			}
			if (!match) {
				continue;
			}
		}
		out.append(t);
	}
	return out;
}

Array FactorioUiNative::trains_group_entries(const Array &p_trains, const String &p_tab, bool p_by_route,
		const String &p_search, const Array &p_stop_names, const String &p_manual_route,
		const String &p_empty_route, const String &p_arrow, const Callable &p_pretty_fn) const {
	std::unordered_map<std::string, int> counts;
	std::unordered_map<std::string, String> key_strs;
	for (int64_t i = 0; i < p_trains.size(); ++i) {
		if (p_trains[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary t = p_trains[i];
		String n;
		if (p_tab == "Groups") {
			n = String(t.get(k_group, ""));
		} else if (p_by_route) {
			n = trains_route_text(t, p_manual_route, p_empty_route, p_arrow);
		} else {
			n = String(t.get(k_stop, ""));
		}
		if (!n.is_empty()) {
			std::string ns = n.utf8().get_data();
			counts[ns] += 1;
			key_strs[ns] = n;
		}
	}
	Array out;
	if (p_by_route) {
		std::vector<String> routes;
		std::unordered_map<std::string, String> plain_cache;
		for (const auto &kv : key_strs) {
			const String &n = kv.second;
			if (n != p_empty_route && n != p_manual_route) {
				routes.push_back(n);
				plain_cache[kv.first] = call_pretty_fn(p_pretty_fn, n);
			}
		}
		std::sort(routes.begin(), routes.end(), [&](const String &a, const String &b) {
			const String &pa = plain_cache[a.utf8().get_data()];
			const String &pb = plain_cache[b.utf8().get_data()];
			return pa.naturalnocasecmp_to(pb) < 0;
		});
		if (counts.count(p_empty_route.utf8().get_data())) {
			routes.push_back(p_empty_route);
		}
		if (counts.count(p_manual_route.utf8().get_data())) {
			routes.push_back(p_manual_route);
		}
		for (const String &n : routes) {
			Array pair;
			pair.append(n);
			pair.append(counts[n.utf8().get_data()]);
			out.append(pair);
		}
		return out;
	}
	if (p_tab == "Stations") {
		for (int64_t i = 0; i < p_stop_names.size(); ++i) {
			String n = String(p_stop_names[i]);
			std::string ns = n.utf8().get_data();
			if (!counts.count(ns) && (p_search.is_empty() || n.to_lower().contains(p_search))) {
				counts[ns] = 0;
				key_strs[ns] = n;
			}
		}
	}
	std::vector<String> names;
	names.reserve(key_strs.size());
	for (const auto &kv : key_strs) {
		names.push_back(kv.second);
	}
	std::sort(names.begin(), names.end());
	for (const String &n : names) {
		Array pair;
		pair.append(n);
		pair.append(counts[n.utf8().get_data()]);
		out.append(pair);
	}
	return out;
}

Dictionary FactorioUiNative::trains_station_entries(const Array &p_trains, const Array &p_stations_overview,
		int p_si, const String &p_search, const Callable &p_pretty_fn) const {
	std::unordered_set<std::string> heading;
	for (int64_t i = 0; i < p_trains.size(); ++i) {
		if (p_trains[i].get_type() == Variant::DICTIONARY) {
			Dictionary t = p_trains[i];
			heading.insert(String(t.get(k_stop, "")).utf8().get_data());
		}
	}
	Dictionary info;
	std::vector<String> names;
	std::unordered_map<std::string, String> plain_cache;
	for (int64_t i = 0; i < p_stations_overview.size(); ++i) {
		if (p_stations_overview[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary st = p_stations_overview[i];
		String name = String(st.get(k_name, ""));
		std::string ns = name.utf8().get_data();
		int st_si = (int)st.get(k_si, 0);
		if ((p_si == 0 || st_si == p_si) && (p_search.is_empty() || name.to_lower().contains(p_search) || heading.count(ns))) {
			if (!info.has(name)) {
				names.push_back(name);
				plain_cache[ns] = call_pretty_fn(p_pretty_fn, name);
			}
			info[name] = st;
		}
	}
	std::sort(names.begin(), names.end(), [&](const String &a, const String &b) {
		const String &pa = plain_cache[a.utf8().get_data()];
		const String &pb = plain_cache[b.utf8().get_data()];
		return pa.naturalnocasecmp_to(pb) < 0;
	});
	Array entries;
	for (const String &n : names) {
		Dictionary st = info[n];
		Array pair;
		pair.append(n);
		pair.append((int)st.get(k_stops, 0));
		entries.append(pair);
	}
	Dictionary out;
	out[k_entries] = entries;
	out[k_info] = info;
	return out;
}

// ============================================================================
// stats_window.gd
// ============================================================================

Array FactorioUiNative::stats_axis_span(int p_seconds) const {
	Array out;
	if (p_seconds <= 60) {
		out.append((double)p_seconds);
		out.append("s");
		return out;
	}
	if (p_seconds <= 3600) {
		out.append((double)p_seconds / 60.0);
		out.append("m");
		return out;
	}
	out.append((double)p_seconds / 3600.0);
	out.append("h");
	return out;
}

String FactorioUiNative::stats_axis_num(double p_v) const {
	if (!std::isfinite(p_v)) {
		return "0";
	}
	if (p_v >= 10.0 || is_equal_approx_d(p_v, std::round(p_v))) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "%d", safe_roundi(p_v));
		return String::utf8(buf);
	}
	double snapped = snapped_d(p_v, 0.1);
	return String::num(snapped);
}

String FactorioUiNative::stats_short_value(double p_v, const String &p_unit) const {
	if (!std::isfinite(p_v)) {
		return "0";
	}
	if (!p_unit.is_empty()) {
		return (p_unit == "J") ? fmt_si(p_v, "J") : fmt_si(p_v / 60.0, "W");
	}
	char buf[64];
	if (p_v >= 1e6) {
		std::snprintf(buf, sizeof(buf), "%.1fM", p_v / 1e6);
		return String::utf8(buf);
	}
	if (p_v >= 1e3) {
		std::snprintf(buf, sizeof(buf), "%.1fk", p_v / 1e3);
		return String::utf8(buf);
	}
	std::snprintf(buf, sizeof(buf), "%d", safe_roundi(p_v));
	return String::utf8(buf);
}

Dictionary FactorioUiNative::stats_graph_layout(Rect2 p_rect, const Array &p_lines,
		const Dictionary &p_colors, const String &p_unit, int p_seconds, double p_ui_scale) const {
	double fs = gd_px(11.0, p_ui_scale);
	double left = gd_px(!p_unit.is_empty() ? 52.0 : 36.0, p_ui_scale);
	double pad8 = gd_px(8.0, p_ui_scale);
	double pad26 = gd_px(26.0, p_ui_scale);
	double pad4 = gd_px(4.0, p_ui_scale);
	double pad20 = gd_px(20.0, p_ui_scale);
	double pad40 = gd_px(40.0, p_ui_scale);
	Rect2 plot((float)left, (float)pad8, p_rect.size.x - (float)left - (float)pad8, p_rect.size.y - (float)pad26);

	double top = 0.0;
	for (int64_t li = 0; li < p_lines.size(); ++li) {
		if (p_lines[li].get_type() != Variant::ARRAY) {
			continue;
		}
		Array l = p_lines[li];
		if (l.size() < 2 || l[1].get_type() != Variant::ARRAY) {
			continue;
		}
		Array vals = l[1];
		for (int64_t vi = 0; vi < vals.size(); ++vi) {
			double v = (double)vals[vi];
			if (std::isfinite(v) && v > top) {
				top = v;
			}
		}
	}

	const int steps = 7;
	Array h_lines;
	for (int i = 0; i <= steps; ++i) {
		double y = (double)plot.get_end().y - (double)plot.size.y * i / (double)steps;
		Array row;
		row.append(y);
		row.append((top > 0.0 || i == 0) ? stats_short_value(top * i / (double)steps, p_unit) : String(""));
		row.append(top > 0.0 || i == 0);
		h_lines.append(row);
	}

	const int ticks = 18;
	Array span = stats_axis_span(p_seconds);
	double span_val = (double)span[0];
	Array v_lines;
	for (int i = 0; i <= ticks; ++i) {
		double x = (double)plot.position.x + (double)plot.size.x * i / (double)ticks;
		Array row;
		row.append(x);
		if (i % 2 == 0) {
			double t = span_val * (1.0 - (double)i / (double)ticks);
			row.append(stats_axis_num(t));
		} else {
			row.append(String(""));
		}
		v_lines.append(row);
	}

	Array polylines;
	if (top > 0.0) {
		for (int64_t li = 0; li < p_lines.size(); ++li) {
			if (p_lines[li].get_type() != Variant::ARRAY) {
				continue;
			}
			Array l = p_lines[li];
			if (l.size() < 2 || l[1].get_type() != Variant::ARRAY) {
				continue;
			}
			Array vals = l[1];
			int64_t n = vals.size();
			if (n < 2) {
				continue;
			}
			PackedVector2Array pts;
			pts.resize(n);
			for (int64_t i = 0; i < n; ++i) {
				double v = (double)vals[i];
				if (!std::isfinite(v)) {
					v = 0.0;
				}
				float px = plot.position.x + plot.size.x * (float)i / (float)(n - 1);
				float py = plot.get_end().y - plot.size.y * (float)(v / top);
				pts.set(i, Vector2(px, py));
			}
			Color col = p_colors.get(String(l[0]), Color(1.0f, 1.0f, 1.0f));
			Array pl;
			pl.append(pts);
			pl.append(col);
			polylines.append(pl);
		}
	}

	Dictionary out;
	out["plot"] = plot;
	out["left"] = left;
	out["fs"] = (int)fs;
	out["pad4"] = pad4;
	out["pad20"] = pad20;
	out["pad40"] = pad40;
	out["top"] = top;
	out["h_lines"] = h_lines;
	out["v_lines"] = v_lines;
	out["polylines"] = polylines;
	return out;
}

Array FactorioUiNative::stats_sorted_rows(const Array &p_rows, int p_side, bool p_is_all) const {
	int col = p_is_all ? (3 + p_side) : (1 + p_side);
	std::vector<Array> vec;
	for (int64_t i = 0; i < p_rows.size(); ++i) {
		if (p_rows[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = p_rows[i];
		if (r.size() >= 5) {
			double val = (double)r[col];
			if (std::isfinite(val) && val > 0.0) {
				vec.push_back(r);
			}
		}
	}
	std::sort(vec.begin(), vec.end(), [col](const Array &a, const Array &b) {
		double va = (double)a[col];
		double vb = (double)b[col];
		if (va != vb) {
			return va > vb;
		}
		return String(a[0]) < String(b[0]);
	});
	Array out;
	for (const Array &r : vec) {
		out.append(r);
	}
	return out;
}

PackedStringArray FactorioUiNative::stats_busiest(const Array &p_rows, bool p_is_all,
		int p_graph_lines) const {
	int per = std::max(0, p_graph_lines / 2);
	PackedStringArray out;
	std::unordered_set<std::string> seen;
	for (int side = 0; side < 2; ++side) {
		Array sorted = stats_sorted_rows(p_rows, side, p_is_all);
		int64_t limit = std::min<int64_t>(per, sorted.size());
		for (int64_t i = 0; i < limit; ++i) {
			Array row = sorted[i];
			String name = String(row[0]);
			std::string ns = name.utf8().get_data();
			if (!seen.count(ns)) {
				seen.insert(ns);
				out.append(name);
			}
		}
	}
	return out;
}

Array FactorioUiNative::stats_storage_rows(const Array &p_storage) const {
	std::vector<Array> vec;
	for (int64_t i = 0; i < p_storage.size(); ++i) {
		if (p_storage[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = p_storage[i];
		if (r.size() >= 3) {
			vec.push_back(r);
		}
	}
	std::sort(vec.begin(), vec.end(), [](const Array &a, const Array &b) {
		return (double)a[2] > (double)b[2];
	});
	Array out;
	for (const Array &r : vec) {
		out.append(r);
	}
	return out;
}

Dictionary FactorioUiNative::stats_electric_summary(const Array &p_flow, const Array &p_rows,
		const Array &p_storage) const {
	Dictionary out;
	if (p_flow.size() >= 6) {
		double f0 = (double)p_flow[0];
		double f1 = (double)p_flow[1];
		double f2 = (double)p_flow[2];
		double f3 = (double)p_flow[3];
		double f4 = (double)p_flow[4];
		double f5 = (double)p_flow[5];
		out["sat_val"] = (f1 > 0.0) ? (f0 / f1) : 0.0;
		out["sat_text"] = fmt_si(f0 * 60.0, "W") + String(" / ") + fmt_si(f1 * 60.0, "W");
		out["prod_val"] = (f3 > 0.0) ? (f2 / f3) : 0.0;
		out["prod_text"] = fmt_si(f2 * 60.0, "W") + String(" / ") + fmt_si(f3 * 60.0, "W");
		out["acc_val"] = (f5 > 0.0) ? (f4 / f5) : 0.0;
		out["acc_text"] = fmt_si(f4, "J") + String(" / ") + fmt_si(f5, "J");
		return out;
	}
	double used = 0.0;
	double made = 0.0;
	for (int64_t i = 0; i < p_rows.size(); ++i) {
		if (p_rows[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = p_rows[i];
		if (r.size() >= 5) {
			used += (double)r[1] / 60.0;
			made += (double)r[2] / 60.0;
		}
	}
	double met = (used > 0.0) ? std::min(used, made) : 0.0;
	double stored = 0.0;
	for (int64_t i = 0; i < p_storage.size(); ++i) {
		if (p_storage[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = p_storage[i];
		if (r.size() >= 3) {
			stored += (double)r[2];
		}
	}
	out["sat_val"] = (used > 0.0) ? (met / used) : 0.0;
	out["sat_text"] = fmt_si(met, "W") + String(" / ") + fmt_si(used, "W");
	out["prod_val"] = (made > 0.0) ? 1.0 : 0.0;
	out["prod_text"] = fmt_si(made, "W") + String(" / ") + fmt_si(made, "W");
	out["acc_val"] = 0.0;
	out["acc_text"] = fmt_si(stored, "J");
	return out;
}

String FactorioUiNative::stats_value_text(double p_v, int p_side, const String &p_kind,
		bool p_is_all) const {
	if (!std::isfinite(p_v)) {
		p_v = 0.0;
	}
	if (p_kind == "electric") {
		return (p_side == 2) ? fmt_si(p_v, "J") : fmt_si(p_v / 60.0, "W");
	}
	// Totals go past 32 bits (a long game's water), as far as a double holds whole numbers.
	const int64_t whole = (int64_t)std::llround(std::fmin(std::fmax(p_v, -9.0e15), 9.0e15));
	if (p_is_all) {
		return fmt_count_text(whole);
	}
	if (p_v >= 1000.0) {
		return fmt_count_text(whole) + String("/m");
	}
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%.1f", p_v);
	return String::utf8(buf).trim_suffix(".0") + String("/m");
}

// ============================================================================
// production_panels.gd
// ============================================================================

String FactorioUiNative::prod_format_num(double p_v) const {
	return fmt_num_trimmed(p_v);
}

String FactorioUiNative::prod_weight_text(double p_grams) const {
	if (!std::isfinite(p_grams)) {
		return "0 g";
	}
	if (p_grams >= 1000000.0) {
		double t = snapped_d(p_grams / 1000000.0, 0.01);
		return fmt_num_trimmed(t) + String(" ton");
	}
	if (p_grams >= 1000.0) {
		double kg = snapped_d(p_grams / 1000.0, 0.1);
		return fmt_num_trimmed(kg) + String(" kg");
	}
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%d g", safe_roundi(p_grams));
	return String::utf8(buf);
}

double FactorioUiNative::prod_have_amount(const Array &p_slots, const Array &p_fluid_boxes,
		const String &p_type, const String &p_name) const {
	if (p_type == "fluid") {
		double total = 0.0;
		for (int64_t i = 0; i < p_fluid_boxes.size(); ++i) {
			if (p_fluid_boxes[i].get_type() != Variant::ARRAY) {
				continue;
			}
			Array b = p_fluid_boxes[i];
			if (b.size() >= 2 && String(b[0]) == p_name) {
				double amt = (double)b[1];
				if (std::isfinite(amt)) {
					total += amt;
				}
			}
		}
		return total;
	}
	int64_t n = 0;
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_slots[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary st = p_slots[i];
		if (String(st.get(k_item, "")) == p_name) {
			n += (int64_t)st.get(k_count, 0);
		}
	}
	return (double)n;
}

int FactorioUiNative::prod_slot_of(bool p_knows_slots, const Array &p_slots, const String &p_name) const {
	if (!p_knows_slots) {
		return 0;
	}
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_slots[i].get_type() == Variant::DICTIONARY) {
			Dictionary st = p_slots[i];
			if (String(st.get(k_item, "")) == p_name) {
				return (int)(i + 1);
			}
		}
	}
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_slots[i].get_type() == Variant::DICTIONARY) {
			Dictionary st = p_slots[i];
			if (st.is_empty()) {
				return (int)(i + 1);
			}
		}
	}
	return 0;
}

PackedInt32Array FactorioUiNative::prod_triangles_above(const PackedVector3Array &p_verts,
		const PackedInt32Array &p_indices, double p_min_y) const {
	const Vector3 *verts = p_verts.ptr();
	const int32_t *indices = p_indices.ptr();
	const int64_t vert_count = p_verts.size();
	const bool indexed = !p_indices.is_empty();
	const int64_t corners = indexed ? p_indices.size() : vert_count;
	std::vector<int32_t> kept;
	kept.reserve((size_t)corners);
	for (int64_t t = 0; t + 2 < corners; t += 3) {
		int32_t tri[3];
		bool above = true;
		for (int64_t c = 0; c < 3; ++c) {
			tri[c] = indexed ? indices[t + c] : (int32_t)(t + c);
			above = above && tri[c] >= 0 && tri[c] < vert_count && (double)verts[tri[c]].y >= p_min_y;
		}
		if (above) {
			kept.insert(kept.end(), tri, tri + 3);
		}
	}
	PackedInt32Array out;
	out.resize((int64_t)kept.size());
	std::copy(kept.begin(), kept.end(), out.ptrw());
	return out;
}

Dictionary FactorioUiNative::prod_fit_preview_camera(const AABB &p_box, Vector2 p_vp_size,
		Vector2 p_footprint, int p_preview_height, double p_preview_tile) const {
	Vector3 centre = p_box.get_center();
	Vector3 dir_to_eye = Vector3(0.0f, 25.0f, 30.0f).normalized();
	double diag = (double)p_box.size.length();
	double eye_dist = std::max(diag * 2.0 + 10.0, 39.0);
	Vector3 eye_offset = dir_to_eye * (float)eye_dist;
	Basis look = Basis::looking_at(-dir_to_eye, Vector3(0.0f, 1.0f, 0.0f));
	Vector3 lx = look.get_column(0);
	Vector3 ly = look.get_column(1);
	double span_x = 0.0;
	double span_y = 0.0;
	for (int i = 0; i < 8; ++i) {
		Vector3 rel = p_box.get_endpoint(i) - centre;
		span_x = std::max(span_x, (double)std::abs(lx.dot(rel)) * 2.0);
		span_y = std::max(span_y, (double)std::abs(ly.dot(rel)) * 2.0);
	}
	double aspect = 400.0 / (double)std::max(1, p_preview_height);
	if (p_vp_size.y > 0.0f && p_vp_size.x > 0.0f) {
		aspect = (double)p_vp_size.x / (double)p_vp_size.y;
	}
	double fit = std::max(span_y, span_x / aspect);
	double min_fit = std::max(
			std::max((double)p_footprint.y, (double)p_box.size.z) * 0.64 + std::max((double)p_box.size.y, 0.5) * 0.77,
			(double)p_footprint.x / aspect);
	double tile_div = (p_preview_tile > 0.0) ? p_preview_tile : 32.0;
	double cam_size = std::max((double)p_preview_height / tile_div, std::max(fit, min_fit) * 1.15);
	double cam_far = eye_dist + diag + 50.0;
	double shadow_dist = eye_dist + diag * 2.0 + 10.0;

	Dictionary out;
	out["cam_size"] = cam_size;
	out["cam_near"] = 0.1;
	out["cam_far"] = cam_far;
	out["cam_transform"] = Transform3D(look, centre + eye_offset);
	out["shadow_dist"] = shadow_dist;
	return out;
}

Dictionary FactorioUiNative::prod_sort_recipes(const Array &p_recipes, const Array &p_groups) const {
	std::vector<Array> rows;
	rows.reserve((size_t)p_recipes.size());
	for (int64_t i = 0; i < p_recipes.size(); ++i) {
		String g0, g1, g2, g3;
		if (i < p_groups.size() && p_groups[i].get_type() == Variant::ARRAY) {
			Array g = p_groups[i];
			if (g.size() >= 4) {
				g0 = String(g[0]);
				g1 = String(g[1]);
				g2 = String(g[2]);
				g3 = String(g[3]);
			}
		}
		Array r;
		r.append(String(p_recipes[i]));
		r.append(g0);
		r.append(g1);
		r.append(g2);
		r.append(g3);
		rows.push_back(r);
	}
	std::sort(rows.begin(), rows.end(), [](const Array &a, const Array &b) {
		static const int order[5] = { 2, 1, 3, 4, 0 };
		for (int idx = 0; idx < 5; ++idx) {
			int k = order[idx];
			String sa = String(a[k]);
			String sb = String(b[k]);
			if (sa != sb) {
				return sa < sb;
			}
		}
		return false;
	});
	Array out_rows;
	Array group_names;
	std::unordered_set<std::string> seen_groups;
	for (const Array &r : rows) {
		out_rows.append(r);
		String g = String(r[1]);
		std::string gs = g.utf8().get_data();
		if (!seen_groups.count(gs)) {
			seen_groups.insert(gs);
			group_names.append(g);
		}
	}
	Dictionary out;
	out["rows"] = out_rows;
	out["group_names"] = group_names;
	return out;
}

Array FactorioUiNative::prod_filter_recipes(const Array &p_rows, const String &p_query,
		const String &p_group, int p_group_count, int p_columns, const Callable &p_recipe_name_fn) const {
	String query = p_query.strip_edges().to_lower();
	int cols = std::max(1, p_columns);
	Array out;
	int cells = 0;
	String sub;
	for (int64_t i = 0; i < p_rows.size(); ++i) {
		if (p_rows[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = p_rows[i];
		if (r.size() < 4) {
			continue;
		}
		String rname = String(r[0]);
		if (!query.is_empty()) {
			String disp = call_pretty_fn(p_recipe_name_fn, rname).to_lower();
			if (!disp.contains(query) && !rname.contains(query)) {
				continue;
			}
		} else if (p_group_count > 1 && String(r[1]) != p_group) {
			continue;
		}
		String rsub = String(r[3]);
		if (cells > 0 && rsub != sub && (cells % cols) != 0 && query.is_empty()) {
			while ((cells % cols) != 0) {
				out.append("");
				++cells;
			}
		}
		sub = rsub;
		out.append(rname);
		++cells;
	}
	return out;
}

// ============================================================================
// preview_anim.gd
// ============================================================================

Dictionary FactorioUiNative::anim_signal_step(double p_t, double p_delta, double p_hold,
		const PackedInt32Array &p_cycle, int p_cur_state, bool p_playing) const {
	Dictionary out;
	if (p_cycle.is_empty() || !p_playing || p_hold <= 0.0) {
		out["t"] = p_t;
		out["state"] = p_cur_state;
		out["changed"] = false;
		return out;
	}
	int64_t n = p_cycle.size();
	double next_t = fposmod_d(p_t + p_delta, p_hold * (double)n);
	int idx = safe_int(std::floor(next_t / p_hold)) % (int)n;
	if (idx < 0) {
		idx += (int)n;
	}
	int next_state = p_cycle[idx];
	out["t"] = next_t;
	out["state"] = next_state;
	out["changed"] = (next_state != p_cur_state);
	return out;
}

Dictionary FactorioUiNative::anim_arm_step(double p_clock, double p_tick, double p_delta, double p_cycle,
		double p_pose_angle, double p_pose_reach, bool p_holding, double p_close,
		double p_close_time, double p_seen_angle, double p_seen_reach, double p_moved_at,
		double p_still, double p_moving_hold, bool p_cur_moving) const {
	double ticks = p_delta * 60.0;
	double next_clock = p_clock + ticks;
	double next_tick = (p_cycle > 0.0) ? fposmod_d(p_tick + ticks, p_cycle) : (p_tick + ticks);
	double step = (p_close_time > 0.0) ? (p_delta / p_close_time) : 1.0;
	double next_close = move_toward_d(p_close, p_holding ? 1.0 : 0.0, step);
	double a = wrapf_d(p_pose_angle, -0.5 * k_tau, 0.5 * k_tau);
	double r = p_pose_reach;
	double next_moved_at = p_moved_at;
	if (std::abs(angle_diff_d(p_seen_angle, a)) > p_still || std::abs(r - p_seen_reach) > p_still) {
		next_moved_at = next_clock;
	}
	bool next_moving = (next_clock - next_moved_at < p_moving_hold) && (next_clock >= next_moved_at);
	Dictionary out;
	out["clock"] = next_clock;
	out["tick"] = next_tick;
	out["close"] = next_close;
	out["seen_angle"] = a;
	out["seen_reach"] = r;
	out["moved_at"] = next_moved_at;
	out["moving"] = next_moving;
	out["moving_changed"] = (next_moving != p_cur_moving);
	return out;
}

// ============================================================================
// preview_turret.gd
// ============================================================================

double FactorioUiNative::turret_orientation(Vector3 p_d) const {
	return fposmod_d(std::atan2((double)p_d.x, -(double)p_d.z) / k_tau, 1.0);
}

Dictionary FactorioUiNative::turret_step_report(double p_clock, double p_delta, double p_report,
		double p_report_ticks, double p_sweep, double p_sweep_seconds,
		const Transform3D &p_base, Vector3 p_target, bool p_first, bool p_has_state,
		double p_st_yaw, double p_aimed, double p_cooldown, double p_owed) const {
	double clamped_delta = std::min(p_delta, 0.1);
	double next_clock = p_clock + clamped_delta;
	double sweep = (p_sweep_seconds > 0.0) ? (p_sweep * std::sin(next_clock * k_tau / p_sweep_seconds)) : 0.0;
	Vector3 aim = p_base.origin + Basis(Vector3(0.0f, 1.0f, 0.0f), (float)(-sweep * k_tau)).xform(p_target - p_base.origin);
	double next_report = p_report - clamped_delta * 60.0;
	bool due = (next_report <= 0.0);
	if (due) {
		next_report += p_report_ticks;
	}

	Dictionary out;
	out["clock"] = next_clock;
	out["aim"] = aim;
	out["report"] = next_report;
	out["due"] = due;
	out["first"] = p_first;
	out["send_idle"] = false;
	out["send_ts"] = false;
	out["yaw_ms"] = 0;
	out["shots"] = 0;
	out["owed"] = p_owed;
	out["aim_x256"] = 0;
	out["aim_z256"] = 0;

	if (due) {
		if (p_first || !p_has_state) {
			out["first"] = false;
			double idle = fposmod_d(-(double)p_base.basis.get_euler().y / k_tau, 1.0);
			out["send_idle"] = true;
			out["yaw_ms"] = safe_roundi(idle * 1000.0);
		} else {
			double goal = turret_orientation(aim - p_base.origin);
			double next_owed = p_owed;
			int shots = 0;
			if (std::abs(wrapf_d(goal - p_st_yaw, -0.5, 0.5)) < p_aimed) {
				next_owed += p_report_ticks / std::max(p_cooldown, 1.0);
				shots = safe_int(next_owed);
				next_owed -= (double)shots;
			} else {
				next_owed = std::min(next_owed, 1.0);
			}
			out["send_ts"] = true;
			out["yaw_ms"] = safe_roundi(goal * 1000.0);
			out["shots"] = shots;
			out["owed"] = next_owed;
			out["aim_x256"] = safe_roundi((double)aim.x * 256.0);
			out["aim_z256"] = safe_roundi((double)aim.z * 256.0);
		}
	}
	return out;
}

Dictionary FactorioUiNative::turret_step_flyers(const Array &p_flyers, int p_tick, double p_clock) const {
	int now = std::isfinite(p_clock) ? safe_int(p_clock * 60.0) : p_tick;
	Array next_flyers;
	for (int64_t i = 0; i < p_flyers.size(); ++i) {
		if (p_flyers[i].get_type() == Variant::ARRAY) {
			Array src = p_flyers[i];
			next_flyers.append(src.duplicate());
		}
	}
	Dictionary out;
	if (next_flyers.is_empty()) {
		out["tick"] = now;
		out["flyers"] = next_flyers;
		out["p"] = Array();
		out["ended"] = Array();
		return out;
	}
	int tick = p_tick;
	int max_steps = std::clamp(now - tick, 0, 600);
	Array ended;
	for (int step = 0; step < max_steps && tick < now; ++step) {
		tick += 1;
		Array surviving;
		for (int64_t i = 0; i < next_flyers.size(); ++i) {
			Array f = next_flyers[i];
			if (f.size() < 6) {
				continue;
			}
			double speed = (double)f[4] + (double)f[5];
			f[4] = speed;
			Vector2 at = f[2];
			Vector2 to = f[3];
			if ((double)at.distance_to(to) <= speed) {
				ended.append(f[0]);
				ended.append(safe_roundi((double)to.x * 256.0));
				ended.append(safe_roundi((double)to.y * 256.0));
			} else {
				f[2] = at.move_toward(to, (float)speed);
				surviving.append(f);
			}
		}
		next_flyers = surviving;
	}
	Array p_arr;
	for (int64_t i = 0; i < next_flyers.size(); ++i) {
		Array f = next_flyers[i];
		if (f.size() < 3) {
			continue;
		}
		Vector2 at = f[2];
		p_arr.append(f[0]);
		p_arr.append(f[1]);
		p_arr.append(safe_roundi((double)at.x * 256.0));
		p_arr.append(safe_roundi((double)at.y * 256.0));
	}
	out["tick"] = tick;
	out["flyers"] = next_flyers;
	out["p"] = p_arr;
	out["ended"] = ended;
	return out;
}

// ============================================================================
// model_preview.gd
// ============================================================================

Dictionary FactorioUiNative::preview_place_camera(Vector3 p_centre, double p_dist, double p_radius,
		double p_tilt_deg, double p_fov_deg, Vector2 p_vp_size, Vector2 p_pan,
		double p_pan_limit) const {
	return compute_place_camera(p_centre, p_dist, p_radius, p_tilt_deg, p_fov_deg, p_vp_size, p_pan, p_pan_limit);
}

Rect2 FactorioUiNative::preview_box_on_screen(const AABB &p_box, const Transform3D &p_world_xf,
		Vector3 p_holder_pos, double p_angle, const Transform3D &p_cam_xf,
		double p_fov_deg, Vector2 p_vp_size) const {
	return unproject_box_screen(p_box, p_world_xf, p_holder_pos, p_angle, p_cam_xf, p_fov_deg, 0.05, 100.0, p_vp_size);
}

Dictionary FactorioUiNative::preview_frame_math(const AABB &p_box, double p_fov_deg, Vector2 p_vp_size,
		double p_tilt_deg, double p_default_tilt, Vector2 p_pan, double p_pan_limit,
		double p_zoom, double p_fill, int p_turn_samples, bool p_is_sprite,
		double p_px_per_tile, double p_picture_zoom, const Transform3D &p_world_xf) const {
	Vector3 mid = p_box.get_center();
	Vector3 holder_pos(-mid.x, 0.0f, -mid.z);
	Vector3 centre(0.0f, mid.y, 0.0f);
	double radius = std::max((double)p_box.size.length() * 0.5, 0.15);
	double half_v = p_fov_deg * 0.5 * k_deg2rad;
	double aspect = (p_vp_size.y > 0.0f) ? ((double)p_vp_size.x / (double)p_vp_size.y) : 1.0;
	double half = std::min(half_v, std::atan(std::tan(half_v) * aspect));
	double sin_half = std::max(std::sin(half), 1e-6);
	double dist = radius / sin_half * 1.05;

	Dictionary placed = compute_place_camera(centre, dist, radius, p_tilt_deg, p_fov_deg, p_vp_size, Vector2(), p_pan_limit);
	if (p_vp_size.x > 0.0f && p_vp_size.y > 0.0f) {
		int samples = p_is_sprite ? 1 : std::clamp(p_turn_samples, 1, 64);
		for (int pass = 0; pass < 3; ++pass) {
			Transform3D cam_local = placed["cam_transform"];
			Transform3D cam_global = p_world_xf * cam_local;
			double cam_near = (double)placed["cam_near"];
			double cam_far = (double)placed["cam_far"];
			double took = 0.0;
			for (int k = 0; k < samples; ++k) {
				double angle = (double)k * k_tau / (double)samples;
				Rect2 r = unproject_box_screen(p_box, p_world_xf, holder_pos, angle, cam_global,
						p_fov_deg, cam_near, cam_far, p_vp_size);
				double rx = std::max((double)p_vp_size.x * 0.5 - (double)r.position.x,
									(double)r.get_end().x - (double)p_vp_size.x * 0.5) / ((double)p_vp_size.x * 0.5);
				double ry = std::max((double)p_vp_size.y * 0.5 - (double)r.position.y,
									(double)r.get_end().y - (double)p_vp_size.y * 0.5) / ((double)p_vp_size.y * 0.5);
				took = std::max(took, std::max(rx, ry));
			}
			if (took <= 0.0) {
				break;
			}
			double fill_safe = (p_fill > 0.0) ? p_fill : 0.78;
			dist = std::max(dist * took / fill_safe, radius * 1.2);
			set_dict(placed, compute_place_camera(centre, dist, radius, p_tilt_deg, p_fov_deg, p_vp_size, Vector2(), p_pan_limit));
		}
	}
	if (p_is_sprite && p_vp_size.y > 0.0f && p_px_per_tile > 0.0 && p_picture_zoom > 0.0) {
		dist = std::max(dist, (double)p_vp_size.y / (2.0 * std::tan(half_v) * p_picture_zoom * p_px_per_tile));
		set_dict(placed, compute_place_camera(centre, dist, radius, p_tilt_deg, p_fov_deg, p_vp_size, Vector2(), p_pan_limit));
	}

	Vector2 final_pan = p_pan;
	if (p_tilt_deg != p_default_tilt || p_zoom != 1.0 || p_pan != Vector2()) {
		set_dict(placed, compute_place_camera(centre, dist * p_zoom, radius, p_tilt_deg, p_fov_deg, p_vp_size, p_pan, p_pan_limit));
		final_pan = placed["pan"];
	}

	Dictionary out;
	out["holder_pos"] = holder_pos;
	out["centre"] = centre;
	out["dist"] = dist;
	out["radius"] = radius;
	out["pan"] = final_pan;
	out["cam_transform"] = placed["cam_transform"];
	out["cam_near"] = placed["cam_near"];
	out["cam_far"] = placed["cam_far"];
	out["shadow_dist"] = placed["shadow_dist"];
	out["ground_y"] = std::min((double)p_box.position.y, 0.0) - 0.01;
	out["fade_from"] = radius * 1.5;
	out["fade_to"] = radius * 4.0;
	return out;
}

Vector2 FactorioUiNative::preview_pan_delta(Vector2 p_pixels, Vector2 p_pan, double p_view_h,
		double p_fit_dist, double p_zoom, double p_fov_deg) const {
	if (!std::isfinite(p_view_h) || p_view_h <= 0.0) {
		return p_pan;
	}
	double per_pixel = 2.0 * p_fit_dist * p_zoom * std::tan(p_fov_deg * 0.5 * k_deg2rad) / p_view_h;
	return p_pan + Vector2(-p_pixels.x, p_pixels.y) * (float)per_pixel;
}

Dictionary FactorioUiNative::preview_orbit_step(Vector2 p_pixels, double p_tilt, double p_drag_deg,
		double p_tilt_min, double p_tilt_max) const {
	Dictionary out;
	out["spin_y_rad"] = (double)p_pixels.x * p_drag_deg * k_deg2rad;
	out["tilt"] = std::clamp(p_tilt + (double)p_pixels.y * p_drag_deg, p_tilt_min, p_tilt_max);
	return out;
}

double FactorioUiNative::preview_zoom_step(double p_zoom, double p_factor, double p_zoom_min,
		double p_zoom_max) const {
	return std::clamp(p_zoom * p_factor, p_zoom_min, p_zoom_max);
}

// ============================================================================
// factorio_ui.gd
// ============================================================================

Dictionary FactorioUiNative::ui_slot_counts(const Array &p_slots) const {
	Dictionary out;
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_slots[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary d = p_slots[i];
		if (d.is_empty()) {
			continue;
		}
		String item = String(d.get(k_item, ""));
		if (item.is_empty()) {
			continue;
		}
		String q = String(d.get(k_quality, ""));
		if (q.is_empty()) {
			q = "normal";
		}
		String key = item + String("\t") + q;
		out[key] = (int64_t)out.get(key, 0) + (int64_t)d.get(k_count, 0);
	}
	return out;
}

bool FactorioUiNative::ui_has_gap(const Array &p_slots, const String &p_role,
		const Dictionary &p_main_filters, const Array &p_cargo_filters) const {
	bool seen_empty = false;
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_role == "main" && p_main_filters.has((int64_t)(i + 1))) {
			continue;
		}
		if (p_role == "cargo" && i < p_cargo_filters.size() && !String(p_cargo_filters[i]).is_empty()) {
			continue;
		}
		if (p_slots[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary s = p_slots[i];
		if (s.is_empty()) {
			seen_empty = true;
		} else if (seen_empty) {
			return true;
		}
	}
	return false;
}

Dictionary FactorioUiNative::ui_fit_shortcuts(Rect2 p_room, const PackedVector2Array &p_col_needs,
		int p_shown_count, double p_alert_h) const {
	double best = -1.0;
	int best_cols = 5;
	int best_rows = 2;
	for (int64_t i = 0; i < p_col_needs.size(); ++i) {
		int cols = (int)(i + 2);
		Vector2 need = p_col_needs[i];
		double nx = std::max((double)need.x, 1e-6);
		double ny = std::max((double)need.y + p_alert_h, 1e-6);
		double fit = std::min(1.0, std::min((double)p_room.size.x / nx, (double)p_room.size.y / ny));
		int rows = safe_ceili((double)p_shown_count / (double)cols);
		bool better = fit > best + 0.001;
		if (std::abs(fit - best) <= 0.001) {
			int cur_diff = std::abs(rows - 2);
			int best_diff = std::abs(best_rows - 2);
			better = cur_diff < best_diff || (rows == best_rows && cols < best_cols);
		}
		if (better) {
			best = fit;
			best_rows = rows;
			best_cols = cols;
		}
	}
	Dictionary out;
	out["cols"] = best_cols;
	out["scale"] = std::clamp(best, 0.1, 1.0);
	return out;
}

Dictionary FactorioUiNative::ui_layout_bottom(Vector2 p_view, Vector2 p_weapons_size,
		Vector2 p_quickbar_size, double p_quickbar_left_px, double p_bar_gap_px) const {
	double qw = (double)p_quickbar_size.x;
	double want = (double)p_view.x * 0.5 - p_quickbar_left_px;
	double min_x = std::min((double)p_weapons_size.x + p_bar_gap_px, ((double)p_view.x - qw) * 0.5);
	double qx = std::clamp(std::max(want, min_x), 0.0, std::max(0.0, (double)p_view.x - qw));
	double qy = (double)p_view.y - (double)p_quickbar_size.y;

	Dictionary out;
	out["quickbar_pos"] = Vector2((float)qx, (float)qy);
	out["weapons_max_scale"] = 1.0;
	return out;
}

Dictionary FactorioUiNative::ui_spread_even(int p_total, const Array &p_slots, const Array &p_added,
		const Array &p_origin, const String &p_role, int p_index, bool p_stack_empty) const {
	Dictionary out;
	Array target_pair;
	target_pair.append(p_role);
	target_pair.append(p_index);
	if (p_slots.has(target_pair) || p_origin == target_pair || !p_stack_empty) {
		out["skip"] = true;
		return out;
	}
	int k = (int)p_slots.size() + 1;
	int each = (k > 0) ? (p_total / k) : 0;
	if (each <= 0) {
		out["skip"] = true;
		return out;
	}
	Array moves;
	Array next_added = p_added.duplicate();
	Array next_slots = p_slots.duplicate();
	int need = each;
	int back = 0;
	int moved_items = 0;
	int orig_idx = (p_origin.size() >= 2) ? (int)p_origin[1] : 0;
	String orig_role = (p_origin.size() >= 1) ? String(p_origin[0]) : String("");

	for (int64_t i = 0; i < p_slots.size() && i < next_added.size(); ++i) {
		Array sp = p_slots[i];
		if (sp.size() < 2) {
			continue;
		}
		int excess = (int)next_added[i] - each;
		int to_new = std::min(excess, need);
		if (to_new > 0) {
			Array m;
			m.append(sp[0]);
			m.append((int)sp[1]);
			m.append(p_role);
			m.append(p_index);
			m.append(to_new);
			moves.append(m);
			need -= to_new;
			moved_items += to_new;
		}
		if (excess - to_new > 0) {
			int to_orig = excess - to_new;
			Array m;
			m.append(sp[0]);
			m.append((int)sp[1]);
			m.append(orig_role);
			m.append(orig_idx);
			m.append(to_orig);
			moves.append(m);
			back += to_orig;
			moved_items += to_orig;
		}
		next_added[i] = each;
	}
	next_slots.append(target_pair);
	next_added.append(each);
	int rest = p_total - k * each;

	out["skip"] = false;
	out["moves"] = moves;
	out["moved_items"] = moved_items;
	out["slots"] = next_slots;
	out["added"] = next_added;
	out["rest"] = rest;
	out["back"] = back;
	return out;
}

Array FactorioUiNative::ui_group_picked(const Array &p_list) const {
	std::vector<String> order;
	std::unordered_map<std::string, int64_t> counts;
	std::unordered_map<std::string, Vector3> positions;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array r = p_list[i];
		if (r.size() < 4 || (int64_t)r[1] <= 0) {
			continue;
		}
		String item = String(r[0]);
		std::string key = item.utf8().get_data();
		if (counts.find(key) == counts.end()) {
			order.push_back(item);
			counts[key] = 0;
			positions[key] = Vector3((float)((int64_t)r[2]) / 256.0f, 0.25f, (float)((int64_t)r[3]) / 256.0f);
		}
		counts[key] += (int64_t)r[1];
	}
	Array out;
	for (const String &item : order) {
		std::string key = item.utf8().get_data();
		Array row;
		row.append(item);
		row.append(counts[key]);
		row.append(positions[key]);
		out.append(row);
	}
	return out;
}

// ============================================================================
// Bindings
// ============================================================================

void FactorioUiNative::_bind_methods() {
	// slot.gd
	ClassDB::bind_method(D_METHOD("slot_freshness_color", "f"), &FactorioUiNative::slot_freshness_color);
	ClassDB::bind_method(D_METHOD("slot_quality_color", "quality", "fallback"), &FactorioUiNative::slot_quality_color);
	ClassDB::bind_method(D_METHOD("slot_extra_lines", "stack", "disabled_color"), &FactorioUiNative::slot_extra_lines);
	ClassDB::bind_method(D_METHOD("slot_hand_left_of", "hand_slot", "stack"), &FactorioUiNative::slot_hand_left_of);
	ClassDB::bind_method(D_METHOD("slot_pie_points", "rect", "done"), &FactorioUiNative::slot_pie_points);
	ClassDB::bind_method(D_METHOD("slot_record_icon_draws", "icons", "rect"), &FactorioUiNative::slot_record_icon_draws);
	ClassDB::bind_method(D_METHOD("slot_parse_extra", "stack"), &FactorioUiNative::slot_parse_extra);

	// hud.gd
	ClassDB::bind_method(D_METHOD("hud_health_state", "hp", "max_hp", "prev_color"), &FactorioUiNative::hud_health_state);
	ClassDB::bind_method(D_METHOD("hud_shield_state", "shield", "max_shield"), &FactorioUiNative::hud_shield_state);
	ClassDB::bind_method(D_METHOD("hud_energy_state", "now", "full"), &FactorioUiNative::hud_energy_state);
	ClassDB::bind_method(D_METHOD("hud_short_key", "key"), &FactorioUiNative::hud_short_key);
	ClassDB::bind_method(D_METHOD("hud_short_label", "label"), &FactorioUiNative::hud_short_label);
	ClassDB::bind_method(D_METHOD("hud_in_a_row", "keys"), &FactorioUiNative::hud_in_a_row);
	ClassDB::bind_method(D_METHOD("hud_range_text", "a", "b"), &FactorioUiNative::hud_range_text);
	ClassDB::bind_method(D_METHOD("hud_format_help", "sections", "action_keys", "key_hex", "caption_hex"), &FactorioUiNative::hud_format_help);

	// space_map.gd
	ClassDB::bind_method(D_METHOD("space_fit_view", "locations", "size", "ui_scale", "planet_size"), &FactorioUiNative::space_fit_view);
	ClassDB::bind_method(D_METHOD("space_to_screen", "map_pos", "size", "view_center", "view_scale"), &FactorioUiNative::space_to_screen);
	ClassDB::bind_method(D_METHOD("space_to_map", "screen_pos", "size", "view_center", "view_scale"), &FactorioUiNative::space_to_map);
	ClassDB::bind_method(D_METHOD("space_planet_radius", "loc", "view_scale", "ui_scale", "planet_size"), &FactorioUiNative::space_planet_radius);
	ClassDB::bind_method(D_METHOD("space_km", "n"), &FactorioUiNative::space_km);
	ClassDB::bind_method(D_METHOD("space_danger_text", "d"), &FactorioUiNative::space_danger_text);
	ClassDB::bind_method(D_METHOD("space_route_ends", "a", "b", "size", "view_center", "view_scale", "ui_scale", "planet_size"), &FactorioUiNative::space_route_ends);
	ClassDB::bind_method(D_METHOD("space_dashed_segments", "a", "b", "dash", "gap"), &FactorioUiNative::space_dashed_segments);
	ClassDB::bind_method(D_METHOD("space_platform_spots", "platforms", "locations", "size", "view_center", "view_scale", "ui_scale", "planet_size"), &FactorioUiNative::space_platform_spots);
	ClassDB::bind_method(D_METHOD("space_pick", "pos", "spots", "locations", "connections", "selected", "size", "view_center", "view_scale", "ui_scale", "planet_size"), &FactorioUiNative::space_pick);
	ClassDB::bind_method(D_METHOD("space_zoom_at", "at", "factor", "size", "view_center", "view_scale"), &FactorioUiNative::space_zoom_at);

	// trains_window.gd
	ClassDB::bind_method(D_METHOD("trains_route_text", "t", "manual_route", "empty_route", "arrow"), &FactorioUiNative::trains_route_text);
	ClassDB::bind_method(D_METHOD("trains_state_text", "t", "train_distance_on", "rich", "remark_color"), &FactorioUiNative::trains_state_text);
	ClassDB::bind_method(D_METHOD("trains_filter", "trains", "si", "search", "factorio_lists", "train_distance_on"), &FactorioUiNative::trains_filter);
	ClassDB::bind_method(D_METHOD("trains_group_entries", "trains", "tab", "by_route", "search", "stop_names", "manual_route", "empty_route", "arrow", "pretty_fn"), &FactorioUiNative::trains_group_entries, DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("trains_station_entries", "trains", "stations_overview", "si", "search", "pretty_fn"), &FactorioUiNative::trains_station_entries, DEFVAL(Callable()));

	// stats_window.gd
	ClassDB::bind_method(D_METHOD("stats_axis_span", "seconds"), &FactorioUiNative::stats_axis_span);
	ClassDB::bind_method(D_METHOD("stats_axis_num", "v"), &FactorioUiNative::stats_axis_num);
	ClassDB::bind_method(D_METHOD("stats_short_value", "v", "unit"), &FactorioUiNative::stats_short_value);
	ClassDB::bind_method(D_METHOD("stats_graph_layout", "rect", "lines", "colors", "unit", "seconds", "ui_scale"), &FactorioUiNative::stats_graph_layout);
	ClassDB::bind_method(D_METHOD("stats_sorted_rows", "rows", "side", "is_all"), &FactorioUiNative::stats_sorted_rows);
	ClassDB::bind_method(D_METHOD("stats_busiest", "rows", "is_all", "graph_lines"), &FactorioUiNative::stats_busiest);
	ClassDB::bind_method(D_METHOD("stats_storage_rows", "storage"), &FactorioUiNative::stats_storage_rows);
	ClassDB::bind_method(D_METHOD("stats_electric_summary", "flow", "rows", "storage"), &FactorioUiNative::stats_electric_summary);
	ClassDB::bind_method(D_METHOD("stats_value_text", "v", "side", "kind", "is_all"), &FactorioUiNative::stats_value_text);

	// production_panels.gd
	ClassDB::bind_method(D_METHOD("prod_format_num", "v"), &FactorioUiNative::prod_format_num);
	ClassDB::bind_method(D_METHOD("prod_weight_text", "grams"), &FactorioUiNative::prod_weight_text);
	ClassDB::bind_method(D_METHOD("prod_have_amount", "slots", "fluid_boxes", "type", "name"), &FactorioUiNative::prod_have_amount);
	ClassDB::bind_method(D_METHOD("prod_slot_of", "knows_slots", "slots", "name"), &FactorioUiNative::prod_slot_of);
	ClassDB::bind_method(D_METHOD("prod_triangles_above", "verts", "indices", "min_y"), &FactorioUiNative::prod_triangles_above);
	ClassDB::bind_method(D_METHOD("prod_fit_preview_camera", "box", "vp_size", "footprint", "preview_height", "preview_tile"), &FactorioUiNative::prod_fit_preview_camera);
	ClassDB::bind_method(D_METHOD("prod_sort_recipes", "recipes", "groups"), &FactorioUiNative::prod_sort_recipes);
	ClassDB::bind_method(D_METHOD("prod_filter_recipes", "rows", "query", "group", "group_count", "columns", "recipe_name_fn"), &FactorioUiNative::prod_filter_recipes, DEFVAL(Callable()));

	// preview_anim.gd
	ClassDB::bind_method(D_METHOD("anim_signal_step", "t", "delta", "hold", "cycle", "cur_state", "playing"), &FactorioUiNative::anim_signal_step);
	ClassDB::bind_method(D_METHOD("anim_arm_step", "clock", "tick", "delta", "cycle", "pose_angle", "pose_reach", "holding", "close", "close_time", "seen_angle", "seen_reach", "moved_at", "still", "moving_hold", "cur_moving"), &FactorioUiNative::anim_arm_step);

	// preview_turret.gd
	ClassDB::bind_method(D_METHOD("turret_orientation", "d"), &FactorioUiNative::turret_orientation);
	ClassDB::bind_method(D_METHOD("turret_step_report", "clock", "delta", "report", "report_ticks", "sweep", "sweep_seconds", "base", "target", "first", "has_state", "st_yaw", "aimed", "cooldown", "owed"), &FactorioUiNative::turret_step_report);
	ClassDB::bind_method(D_METHOD("turret_step_flyers", "flyers", "tick", "clock"), &FactorioUiNative::turret_step_flyers);

	// model_preview.gd
	ClassDB::bind_method(D_METHOD("preview_place_camera", "centre", "dist", "radius", "tilt_deg", "fov_deg", "vp_size", "pan", "pan_limit"), &FactorioUiNative::preview_place_camera);
	ClassDB::bind_method(D_METHOD("preview_box_on_screen", "box", "world_xf", "holder_pos", "angle", "cam_xf", "fov_deg", "vp_size"), &FactorioUiNative::preview_box_on_screen);
	ClassDB::bind_method(D_METHOD("preview_frame_math", "box", "fov_deg", "vp_size", "tilt_deg", "default_tilt", "pan", "pan_limit", "zoom", "fill", "turn_samples", "is_sprite", "px_per_tile", "picture_zoom", "world_xf"), &FactorioUiNative::preview_frame_math);
	ClassDB::bind_method(D_METHOD("preview_pan_delta", "pixels", "pan", "view_h", "fit_dist", "zoom", "fov_deg"), &FactorioUiNative::preview_pan_delta);
	ClassDB::bind_method(D_METHOD("preview_orbit_step", "pixels", "tilt", "drag_deg", "tilt_min", "tilt_max"), &FactorioUiNative::preview_orbit_step);
	ClassDB::bind_method(D_METHOD("preview_zoom_step", "zoom", "factor", "zoom_min", "zoom_max"), &FactorioUiNative::preview_zoom_step);

	// factorio_ui.gd
	ClassDB::bind_method(D_METHOD("ui_slot_counts", "slots"), &FactorioUiNative::ui_slot_counts);
	ClassDB::bind_method(D_METHOD("ui_has_gap", "slots", "role", "main_filters", "cargo_filters"), &FactorioUiNative::ui_has_gap);
	ClassDB::bind_method(D_METHOD("ui_fit_shortcuts", "room", "col_needs", "shown_count", "alert_h"), &FactorioUiNative::ui_fit_shortcuts);
	ClassDB::bind_method(D_METHOD("ui_layout_bottom", "view", "weapons_size", "quickbar_size", "quickbar_left_px", "bar_gap_px"), &FactorioUiNative::ui_layout_bottom);
	ClassDB::bind_method(D_METHOD("ui_spread_even", "total", "slots", "added", "origin", "role", "index", "stack_empty"), &FactorioUiNative::ui_spread_even);
	ClassDB::bind_method(D_METHOD("ui_group_picked", "list"), &FactorioUiNative::ui_group_picked);
}

} // namespace godot
