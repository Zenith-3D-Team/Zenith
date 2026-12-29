// SPDX-License-Identifier: GPL-3.0-or-later

#include "menu_core_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/char_string.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <winioctl.h>
#else
#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif
#endif

using namespace godot;

namespace {

constexpr int32_t MAX_RCON_PACKET_BYTES = 16 * 1024 * 1024;
constexpr uint32_t MAX_RELAY_ERR_BYTES = 65536;
constexpr int32_t MAX_RECURSE_DEPTH = 64;
constexpr int32_t MAX_MOD_BFS_STEPS = 4096;

inline int32_t read_i32_le(const uint8_t *p) {
	uint32_t u = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
	int32_t s = 0;
	std::memcpy(&s, &u, sizeof(s));
	return s;
}

inline void write_i32_le(uint8_t *p, int32_t v) {
	uint32_t u = 0;
	std::memcpy(&u, &v, sizeof(u));
	p[0] = (uint8_t)(u & 0xffu);
	p[1] = (uint8_t)((u >> 8) & 0xffu);
	p[2] = (uint8_t)((u >> 16) & 0xffu);
	p[3] = (uint8_t)((u >> 24) & 0xffu);
}

inline int64_t floor_div_i64(int64_t a, int64_t b) {
	int64_t q = a / b;
	int64_t r = a % b;
	if (r != 0 && ((r < 0) != (b < 0))) {
		--q;
	}
	return q;
}

// Howard Hinnant's civil-from-days (days since 1970-01-01).
inline void civil_from_days(int64_t z, int32_t &out_y, int32_t &out_m, int32_t &out_d) {
	z += 719468;
	const int64_t era = (z >= 0 ? z : z - 146096) / 146097;
	const uint64_t doe = (uint64_t)(z - era * 146097);
	const uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
	const int64_t y = (int64_t)yoe + era * 400;
	const uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
	const uint64_t mp = (5 * doy + 2) / 153;
	const uint64_t d = doy - (153 * mp + 2) / 5 + 1;
	const uint64_t m = mp + (mp < 10 ? 3 : -9);
	out_y = (int32_t)(y + (m <= 2 ? 1 : 0));
	out_m = (int32_t)m;
	out_d = (int32_t)d;
}

inline void put_section_key(Dictionary &out, const String &sec, const String &key, const Variant &val) {
	Dictionary d;
	if (out.has(sec) && out[sec].get_type() == Variant::DICTIONARY) {
		set_dict(d, out[sec]);
	} else {
		out[sec] = d;
	}
	d[key] = val;
}

enum FactorioKind {
	FK_VOLUME = 0,
	FK_BOOL = 1,
	FK_MINUTES = 2,
	FK_WAGONS = 3,
};

struct FactorioMapEntry {
	const char *ini_key;
	const char *sec;
	const char *key;
	FactorioKind kind;
};

static const FactorioMapEntry FACTORIO_MAP[] = {
	{"sound/master-volume", "sound", "master", FK_VOLUME},
	{"sound/game-effects-volume", "sound", "effects", FK_VOLUME},
	{"sound/music-volume", "sound", "music", FK_VOLUME},
	{"sound/gui-effects-volume", "sound", "ui", FK_VOLUME},
	{"sound/walking-sound-volume", "sound", "walking", FK_VOLUME},
	{"sound/environment-sounds-volume", "sound", "environment", FK_VOLUME},
	{"sound/weapons-volume", "sound", "weapons", FK_VOLUME},
	{"sound/explosions-volume", "sound", "explosions", FK_VOLUME},
	{"sound/enemies-volume", "sound", "enemies", FK_VOLUME},
	{"sound/world-ambient-volume", "sound", "ambient", FK_VOLUME},
	{"sound/wind-volume", "sound", "wind", FK_VOLUME},
	{"sound/alerts-volume", "sound", "alerts", FK_VOLUME},
	{"graphics/v-sync", "graphics", "vsync", FK_BOOL},
	{"graphics/minimize-on-focus-loss", "graphics", "minimize_on_focus_loss", FK_BOOL},
	{"graphics/show-clouds", "graphics", "clouds", FK_BOOL},
	{"graphics/show-decoratives", "graphics", "decoratives", FK_BOOL},
	{"interface/smart-belt-building", "interface", "smart_belt_building", FK_BOOL},
	{"interface/lock-belt-building-to-straight-line", "interface", "lock_belt_straight", FK_BOOL},
	{"interface/show-inserter-arrows-when-detailed-info-is-on", "interface", "alt_inserter_arrows", FK_BOOL},
	{"interface/show-pump-arrows-when-detailed-info-is-on", "interface", "alt_pump_arrows", FK_BOOL},
	{"interface/show-machine-arrows-when-detailed-info-is-on", "interface", "alt_machine_arrows", FK_BOOL},
	{"interface/show-combinator-settings-when-detailed-info-is-on", "interface", "alt_combinators", FK_BOOL},
	{"interface/show-minimap", "map", "minimap", FK_BOOL},
	{"interface/show-fluid-segment-visualization", "interface", "fluid_vis", FK_BOOL},
	{"interface/show-fluid-segment-visualization-when-selected", "interface", "fluid_vis_selected", FK_BOOL},
	{"interface/show-turret-radius-when-blueprinting", "interface", "turret_radius", FK_BOOL},
	{"interface/show-rail-block-visualization", "interface", "rail_block_vis", FK_BOOL},
	{"interface/train-visualization-length", "interface", "train_vis_length", FK_WAGONS},
	{"interface/zoom-towards-cursor", "interface", "zoom_to_cursor", FK_BOOL},
	{"interface/enable-recipe-notifications", "interface", "recipe_notifications", FK_BOOL},
	{"interface/show-mod-owners-in-tooltips", "interface", "mod_owners", FK_BOOL},
	{"interface/pick-ghost-cursor", "interface", "pick_ghost_cursor", FK_BOOL},
	{"interface/show-total-raw-in-recipe-tooltips", "interface", "show_total_raw", FK_BOOL},
	{"interface/show-missing-logistic-network-icon", "interface", "missing_network_icon", FK_BOOL},
	{"other/autosave-interval", "factorio", "autosave_interval", FK_MINUTES},
};

inline bool is_game_mod(const String &name) {
	return name == "base" || name == "elevated-rails" || name == "quality" ||
			name == "recycler" || name == "space-age";
}

inline bool is_ascii_digit(char32_t c) {
	return c >= '0' && c <= '9';
}

inline bool is_ascii_ident_char(char32_t c) {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

inline bool parse_name_version(const String &s, String &out_name, String &out_ver) {
	// Matches ^(.+)_(\d+\.\d+\.\d+)$
	int32_t sep = s.rfind("_");
	if (sep <= 0) {
		return false;
	}
	String ver = s.substr(sep + 1);
	PackedStringArray parts = ver.split(".");
	if (parts.size() != 3) {
		return false;
	}
	for (int i = 0; i < 3; ++i) {
		if (parts[i].is_empty() || !parts[i].is_valid_int()) {
			return false;
		}
		for (int j = 0; j < parts[i].length(); ++j) {
			if (!is_ascii_digit(parts[i][j])) {
				return false;
			}
		}
	}
	out_name = s.substr(0, sep);
	out_ver = ver;
	return !out_name.is_empty();
}

Dictionary strip_comments_rec(const Dictionary &d, int32_t depth) {
	Dictionary out;
	if (depth > MAX_RECURSE_DEPTH) {
		return out;
	}
	Array keys = d.keys();
	for (int i = 0; i < keys.size(); ++i) {
		Variant k = keys[i];
		String ks = String(k);
		if (ks.begins_with("_")) {
			continue;
		}
		Variant v = d[k];
		if (v.get_type() == Variant::DICTIONARY) {
			out[k] = strip_comments_rec(v, depth + 1);
		} else {
			out[k] = v;
		}
	}
	return out;
}

Dictionary merged_rec(const Dictionary &base, const Dictionary &over, int32_t depth) {
	Dictionary out = base.duplicate(true);
	if (depth > MAX_RECURSE_DEPTH) {
		return out;
	}
	Array keys = over.keys();
	for (int i = 0; i < keys.size(); ++i) {
		Variant k = keys[i];
		Variant ov = over[k];
		Variant bv = out.get(k, Variant());
		if (ov.get_type() == Variant::DICTIONARY && bv.get_type() == Variant::DICTIONARY) {
			out[k] = merged_rec(bv, ov, depth + 1);
		} else {
			out[k] = ov;
		}
	}
	return out;
}

int32_t diff_rec(const Variant &a, const Variant &b, int32_t depth) {
	if (depth > MAX_RECURSE_DEPTH) {
		return 0;
	}
	if (a.get_type() == Variant::DICTIONARY && b.get_type() == Variant::DICTIONARY) {
		Dictionary da = a;
		Dictionary db = b;
		int32_t n = 0;
		Array ak = da.keys();
		for (int i = 0; i < ak.size(); ++i) {
			Variant k = ak[i];
			n += diff_rec(da[k], db.get(k, Variant()), depth + 1);
		}
		Array bk = db.keys();
		for (int i = 0; i < bk.size(); ++i) {
			if (!da.has(bk[i])) {
				++n;
			}
		}
		return n;
	}
	bool a_num = (a.get_type() == Variant::FLOAT || a.get_type() == Variant::INT);
	bool b_num = (b.get_type() == Variant::FLOAT || b.get_type() == Variant::INT);
	if (a_num && b_num) {
		double fa = (double)a;
		double fb = (double)b;
		if (!std::isfinite(fa) || !std::isfinite(fb)) {
			return (std::isnan(fa) && std::isnan(fb)) ? 0 : 1;
		}
		return std::abs(fa - fb) < 1e-9 ? 0 : 1;
	}
	return (a == b) ? 0 : 1;
}

Vector2i parse_resolution_helper(const String &res) {
	int32_t xpos = res.find("x");
	if (xpos < 0) {
		return Vector2i();
	}
	String sx = res.get_slice("x", 0);
	String sy = res.get_slice("x", 1);
	int32_t wx = (int32_t)sx.to_int();
	int32_t wy = (int32_t)sy.to_int();
	if (wx >= 320 && wy >= 240) {
		return Vector2i(wx, wy);
	}
	return Vector2i();
}

String pretty_name(const String &raw) {
	PackedStringArray parts = raw.split("-", false);
	String out;
	for (int i = 0; i < parts.size(); ++i) {
		if (i > 0) {
			out += " ";
		}
		String p = parts[i];
		if (!p.is_empty()) {
			out += p.substr(0, 1).to_upper() + p.substr(1);
		}
	}
	return out;
}

String icon_label_helper(const String &key) {
	String kind = key.get_slice(":", 0);
	String rest = key.get_slice(":", 1);
	if (rest.is_empty()) {
		rest = key;
	}
	String name = pretty_name(rest);
	if (kind == "technology") {
		return name + " (tech)";
	}
	if (kind == "item-group") {
		return name + " (group)";
	}
	if (kind == "entity" || kind == "recipe" || kind == "fluid") {
		return name + " (" + kind + ")";
	}
	return name;
}

} // namespace

// --- RCON ----------------------------------------------------------------------------------------

PackedByteArray MenuCoreNative::rcon_encode_packet(int32_t p_id, int32_t p_kind, const String &p_body) const {
	CharString utf8 = p_body.utf8();
	int32_t body_len = utf8.length();
	if (body_len < 0 || body_len > MAX_RCON_PACKET_BYTES - 10) {
		return PackedByteArray();
	}
	int32_t payload_len = 4 + 4 + body_len + 2;
	int64_t total_len = 4 + (int64_t)payload_len;
	PackedByteArray out;
	if (out.resize(total_len) != OK) {
		return PackedByteArray();
	}
	uint8_t *w = out.ptrw();
	write_i32_le(w, payload_len);
	write_i32_le(w + 4, p_id);
	write_i32_le(w + 8, p_kind);
	if (body_len > 0) {
		std::memcpy(w + 12, utf8.get_data(), (size_t)body_len);
	}
	w[12 + body_len] = 0;
	w[13 + body_len] = 0;
	return out;
}

Dictionary MenuCoreNative::rcon_try_pop_packet(const PackedByteArray &p_buffer) const {
	Dictionary res;
	int64_t sz = p_buffer.size();
	if (sz < 4) {
		res["ok"] = false;
		return res;
	}
	const uint8_t *r = p_buffer.ptr();
	int32_t pkt_size = read_i32_le(r);
	if (pkt_size < 10 || pkt_size > MAX_RCON_PACKET_BYTES) {
		res["ok"] = false;
		res["error"] = "Invalid RCON packet size";
		return res;
	}
	if (sz < 4 + (int64_t)pkt_size) {
		res["ok"] = false;
		return res;
	}
	int32_t id = read_i32_le(r + 4);
	int32_t kind = read_i32_le(r + 8);
	int32_t body_len = pkt_size - 10;
	String body = body_len > 0 ? String::utf8(reinterpret_cast<const char *>(r + 12), body_len) : String();
	res["ok"] = true;
	res["id"] = id;
	res["kind"] = kind;
	res["body"] = body;
	res["consumed"] = (int64_t)4 + (int64_t)pkt_size;
	return res;
}

Dictionary MenuCoreNative::rcon_parse_relay_header(const PackedByteArray &p_buffer) const {
	Dictionary res;
	int64_t sz = p_buffer.size();
	if (sz < 4) {
		res["state"] = "need_more";
		return res;
	}
	const uint8_t *r = p_buffer.ptr();
	if (r[0] == 'Z' && r[1] == 'R' && r[2] == 'C' && r[3] == '1') {
		res["state"] = "ok";
		res["consumed"] = 4;
		return res;
	}
	if (r[0] == 'Z' && r[1] == 'R' && r[2] == 'L' && r[3] == '!') {
		if (sz < 8) {
			res["state"] = "need_more";
			return res;
		}
		uint32_t msg_sz = ((uint32_t)r[4] << 24) | ((uint32_t)r[5] << 16) | ((uint32_t)r[6] << 8) | (uint32_t)r[7];
		if (msg_sz > MAX_RELAY_ERR_BYTES) {
			res["state"] = "refused";
			res["reason"] = "relay message too large";
			res["consumed"] = 8;
			return res;
		}
		if ((uint64_t)sz < 8ULL + (uint64_t)msg_sz) {
			res["state"] = "need_more";
			return res;
		}
		String reason = msg_sz > 0 ? String::utf8(reinterpret_cast<const char *>(r + 8), (int)msg_sz) : String();
		res["state"] = "refused";
		res["reason"] = reason;
		res["consumed"] = (int64_t)(8ULL + (uint64_t)msg_sz);
		return res;
	}
	res["state"] = "not_relay";
	return res;
}

// --- Factorio Settings ---------------------------------------------------------------------------

Dictionary MenuCoreNative::factorio_parse_ini(const String &p_text) const {
	Dictionary out;
	String section;
	PackedStringArray raw_lines = p_text.split("\n");
	for (int i = 0; i < raw_lines.size(); ++i) {
		String line = raw_lines[i].strip_edges();
		if (line.begins_with("[")) {
			section = line.trim_prefix("[").trim_suffix("]").strip_edges();
			continue;
		}
		if (section == "controls" || section == "path" || line.is_empty() ||
				line.begins_with(";") || line.begins_with("#")) {
			continue;
		}
		int32_t eq = line.find("=");
		if (eq <= 0) {
			continue;
		}
		String k = line.substr(0, eq).strip_edges();
		String v = line.substr(eq + 1).strip_edges();
		out[section + "/" + k] = v;
	}
	return out;
}

Dictionary MenuCoreNative::factorio_values_from(const String &p_text) const {
	Dictionary lines = factorio_parse_ini(p_text);
	Dictionary out;
	for (const FactorioMapEntry &e : FACTORIO_MAP) {
		String k(e.ini_key);
		if (!lines.has(k)) {
			continue;
		}
		String raw = String(lines[k]);
		if (e.kind == FK_VOLUME) {
			if (!raw.is_valid_float()) {
				continue;
			}
			double f = raw.to_float();
			if (!std::isfinite(f)) {
				continue;
			}
			put_section_key(out, String(e.sec), String(e.key), std::clamp(f, 0.0, 1.0));
		} else if (e.kind == FK_BOOL) {
			if (raw != "true" && raw != "false") {
				continue;
			}
			put_section_key(out, String(e.sec), String(e.key), raw == "true");
		} else if (e.kind == FK_MINUTES) {
			if (!raw.is_valid_int()) {
				continue;
			}
			put_section_key(out, String(e.sec), String(e.key), std::max<int64_t>(0, raw.to_int()));
		} else if (e.kind == FK_WAGONS) {
			if (!raw.is_valid_int()) {
				continue;
			}
			put_section_key(out, String(e.sec), String(e.key), std::clamp<int64_t>(raw.to_int(), 0, 12));
		}
	}

	String smoke = String(lines.get("graphics/show-smoke", ""));
	String particles = String(lines.get("graphics/show-particles", ""));
	if (smoke == "false" || particles == "false") {
		put_section_key(out, "graphics", "effects", false);
	} else if (smoke == "true" || particles == "true") {
		put_section_key(out, "graphics", "effects", true);
	}
	if (lines.has("graphics/full-screen")) {
		put_section_key(out, "graphics", "window_mode",
				String(lines["graphics/full-screen"]) == "true" ? "fullscreen" : "windowed");
	}
	if (lines.has("graphics/color-filter")) {
		String filter = String(lines["graphics/color-filter"]);
		static const char *CF[] = {
			"protanopia", "deuteranopia", "tritanopia",
			"protanopia-correction", "deuteranopia-correction", "tritanopia-correction"
		};
		bool known = false;
		for (const char *c : CF) {
			if (filter == c) {
				known = true;
				break;
			}
		}
		put_section_key(out, "graphics", "color_filter", known ? filter : String("none"));
	}

	// UI scale
	String scale;
	String custom;
	bool check_custom = false;
	if (lines.has("interface/ui-scale-mode")) {
		if (String(lines["interface/ui-scale-mode"]) != "custom") {
			scale = "auto";
		} else {
			custom = String(lines.get("interface/custom-ui-scale", "1"));
			check_custom = true;
		}
	} else if (lines.has("interface/automatic-ui-scale")) {
		if (String(lines["interface/automatic-ui-scale"]) == "true") {
			scale = "auto";
		} else {
			custom = String(lines.get("interface/ui-scale", "1"));
			check_custom = true;
		}
	}
	if (check_custom && custom.is_valid_float()) {
		double cf = custom.to_float();
		if (std::isfinite(cf)) {
			static const char *SCALES_S[] = {"0.75", "1.0", "1.25", "1.5", "1.75", "2.0"};
			static const double SCALES_V[] = {0.75, 1.0, 1.25, 1.5, 1.75, 2.0};
			double best_diff = 1e30;
			for (int i = 0; i < 6; ++i) {
				double d = std::abs(SCALES_V[i] - cf);
				if (d < best_diff) {
					best_diff = d;
					scale = SCALES_S[i];
				}
			}
		}
	}
	if (!scale.is_empty()) {
		put_section_key(out, "interface", "ui_scale", scale);
	}

	String locale = String(lines.get("general/locale", ""));
	if (!locale.is_empty() && locale != "auto") {
		put_section_key(out, "general", "locale", locale);
	}

	static const char *MODE_KEYS[] = {
		"input/vehicle-driving-mode",
		"input/vehicle-driving-mode-keyboard",
		"interface/vehicle-driving-mode"
	};
	for (const char *mk : MODE_KEYS) {
		String mode = String(lines.get(String(mk), "")).to_lower();
		if (mode == "heading" || mode == "steering") {
			put_section_key(out, "interface", "vehicle_driving_mode", mode);
			break;
		}
	}
	return out;
}

// --- Mod Choices ---------------------------------------------------------------------------------

Dictionary MenuCoreNative::mod_parse_states(const String &p_zenith_mods_json, const String &p_mod_list_json) const {
	Dictionary out;
	auto parse_mods_arr = [](const String &txt) -> Array {
		Array res;
		if (txt.is_empty()) {
			return res;
		}
		Variant parsed = JSON::parse_string(txt);
		if (parsed.get_type() != Variant::DICTIONARY) {
			return res;
		}
		Dictionary d = parsed;
		Variant mods = d.get("mods", Array());
		if (mods.get_type() != Variant::ARRAY) {
			return res;
		}
		Array arr = mods;
		for (int i = 0; i < arr.size(); ++i) {
			if (arr[i].get_type() == Variant::DICTIONARY) {
				res.append(arr[i]);
			}
		}
		return res;
	};

	if (!p_zenith_mods_json.is_empty()) {
		Array list = parse_mods_arr(p_zenith_mods_json);
		for (int i = 0; i < list.size(); ++i) {
			Dictionary m = list[i];
			out[String(m.get("name", ""))] = (bool)m.get("enabled", false);
		}
		return out;
	}
	Array list = parse_mods_arr(p_mod_list_json);
	bool synced = false;
	for (int i = 0; i < list.size(); ++i) {
		Dictionary m = list[i];
		if (m.has("version")) {
			synced = true;
			break;
		}
	}
	for (int i = 0; i < list.size(); ++i) {
		Dictionary m = list[i];
		String name = String(m.get("name", ""));
		bool on = (bool)m.get("enabled", true);
		if (!synced && (on || is_game_mod(name))) {
			out[name] = on;
		} else if (synced && on && !m.has("version")) {
			out[name] = true;
		}
	}
	return out;
}

bool MenuCoreNative::mod_newer_version(const String &p_a, const String &p_b) const {
	PackedStringArray pa = p_a.split(".");
	PackedStringArray pb = p_b.split(".");
	int64_t n = std::max<int64_t>(pa.size(), pb.size());
	for (int64_t i = 0; i < n; ++i) {
		int64_t x = (i < pa.size()) ? pa[i].to_int() : 0;
		int64_t y = (i < pb.size()) ? pb[i].to_int() : 0;
		if (x != y) {
			return x > y;
		}
	}
	return false;
}

String MenuCoreNative::mod_highest_version(const Array &p_versions) const {
	String best;
	for (int i = 0; i < p_versions.size(); ++i) {
		String v = String(p_versions[i]);
		if (best.is_empty() || mod_newer_version(v, best)) {
			best = v;
		}
	}
	return best;
}

Array MenuCoreNative::mod_parse_dependencies(const Array &p_deps) const {
	Array out;
	for (int i = 0; i < p_deps.size(); ++i) {
		String s = String(p_deps[i]).strip_edges();
		if (s.is_empty()) {
			continue;
		}
		String prefix;
		if (s.begins_with("(?)")) {
			prefix = "(?)";
			s = s.substr(3).strip_edges();
		} else if (s.begins_with("!") || s.begins_with("?") || s.begins_with("~") || s.begins_with("+")) {
			prefix = s.substr(0, 1);
			s = s.substr(1).strip_edges();
		}
		if (s.is_empty()) {
			continue;
		}
		// Strip trailing version constraint: (<= | >= | = | < | >)\s*\S+$
		int32_t op_pos = -1;
		static const char *OPS[] = {"<=", ">=", "=", "<", ">"};
		for (const char *op : OPS) {
			int32_t p = s.find(op);
			if (p > 0 && (op_pos < 0 || p < op_pos)) {
				op_pos = p;
			}
		}
		String name = (op_pos > 0) ? s.substr(0, op_pos).strip_edges() : s;
		if (name.is_empty()) {
			continue;
		}
		Array pair;
		pair.append(prefix);
		pair.append(name);
		out.append(pair);
	}
	return out;
}

Dictionary MenuCoreNative::mod_scan_folder_names(const PackedStringArray &p_files, const PackedStringArray &p_dirs,
		const Dictionary &p_dir_infos, const String &p_mods_dir) const {
	Dictionary out;
	auto put = [&out](const String &name, const String &ver, const String &at) {
		Dictionary vers;
		if (out.has(name) && out[name].get_type() == Variant::DICTIONARY) {
			set_dict(vers, out[name]);
		} else {
			out[name] = vers;
		}
		vers[ver] = at;
	};
	for (int i = 0; i < p_files.size(); ++i) {
		String f = p_files[i];
		if (!f.to_lower().ends_with(".zip")) {
			continue;
		}
		String stem = f.substr(0, f.length() - 4);
		String name, ver;
		if (parse_name_version(stem, name, ver)) {
			put(name, ver, p_mods_dir.path_join(f));
		}
	}
	for (int i = 0; i < p_dirs.size(); ++i) {
		String d = p_dirs[i];
		String name, ver;
		if (parse_name_version(d, name, ver)) {
			put(name, ver, p_mods_dir.path_join(d));
		} else if (p_dir_infos.has(d) && p_dir_infos[d].get_type() == Variant::DICTIONARY) {
			Dictionary info = p_dir_infos[d];
			if (!info.is_empty()) {
				put(String(info.get("name", d)), String(info.get("version", "0.0.0")), p_mods_dir.path_join(d));
			}
		}
	}
	out.erase("factorio-3d-bridge");
	return out;
}

Dictionary MenuCoreNative::mod_resolve_add_to(const Dictionary &p_running, const Array &p_wanted,
		const Dictionary &p_have, const Dictionary &p_infos) const {
	Dictionary running = p_running.duplicate();
	Array added;
	Array left_out;

	auto deps_for = [this, &p_infos](const String &name) -> Array {
		if (!p_infos.has(name) || p_infos[name].get_type() != Variant::DICTIONARY) {
			return Array();
		}
		Dictionary info = p_infos[name];
		Variant deps_v = info.get("dependencies", Array());
		if (deps_v.get_type() != Variant::ARRAY) {
			return Array();
		}
		return mod_parse_dependencies(deps_v);
	};

	for (int wi = 0; wi < p_wanted.size(); ++wi) {
		String name = String(p_wanted[wi]);
		if (running.has(name)) {
			continue;
		}
		std::vector<String> closure;
		std::unordered_set<std::string> closure_set;
		struct QItem {
			String mod;
			bool req;
		};
		std::vector<QItem> queue;
		queue.push_back({name, true});
		size_t qhead = 0;
		String why;
		int32_t steps = 0;

		while (qhead < queue.size() && why.is_empty() && steps < MAX_MOD_BFS_STEPS) {
			++steps;
			QItem next = queue[qhead++];
			String n = next.mod;
			std::string n_utf8 = n.utf8().get_data();
			if (closure_set.find(n_utf8) != closure_set.end() || running.has(n) || n == "base" || n == "core") {
				continue;
			}
			if (is_game_mod(n) || !p_have.has(n)) {
				if (!next.req) {
					// optional/recommended missing
				} else if (!is_game_mod(n)) {
					why = "needs " + n + ", which isn't in the mods folder";
				} else if (n == name) {
					why = "Wube's mods follow the save";
				} else {
					why = "needs " + n + ", which isn't on";
				}
				continue;
			}
			closure_set.insert(n_utf8);
			closure.push_back(n);
			Array deps = deps_for(n);
			for (int di = 0; di < deps.size(); ++di) {
				Array d = deps[di];
				String pfx = String(d[0]);
				if (pfx.is_empty() || pfx == "~" || pfx == "+") {
					queue.push_back({String(d[1]), pfx != "+"});
				}
			}
		}

		if (why.is_empty()) {
			for (const String &n : closure) {
				Array deps = deps_for(n);
				for (int di = 0; di < deps.size(); ++di) {
					Array d = deps[di];
					if (String(d[0]) == "!") {
						String target = String(d[1]);
						std::string t_utf8 = target.utf8().get_data();
						if (running.has(target) || closure_set.find(t_utf8) != closure_set.end()) {
							why = n + String(" can't run with ") + target;
						}
					}
				}
			}
			Array rkeys = running.keys();
			for (int ri = 0; ri < rkeys.size(); ++ri) {
				String r = String(rkeys[ri]);
				Array deps = deps_for(r);
				for (int di = 0; di < deps.size(); ++di) {
					Array d = deps[di];
					if (String(d[0]) == "!") {
						String target = String(d[1]);
						std::string t_utf8 = target.utf8().get_data();
						if (closure_set.find(t_utf8) != closure_set.end()) {
							why = r + " can't run with " + target;
						}
					}
				}
			}
		}

		if (!why.is_empty()) {
			left_out.append(name + ": " + why);
			continue;
		}
		for (const String &n : closure) {
			running[n] = "";
			added.append(n);
		}
	}

	Dictionary res;
	res["running"] = running;
	res["added"] = added;
	res["left_out"] = left_out;
	return res;
}

// --- Saves ---------------------------------------------------------------------------------------

String MenuCoreNative::saves_clean_name(const String &p_name) const {
	String trimmed = p_name.strip_edges();
	String out;
	for (int i = 0; i < trimmed.length(); ++i) {
		char32_t ch = trimmed[i];
		if (is_ascii_ident_char(ch) || ch == ' ' || ch == '-' || ch == '_' ||
				ch == '.' || ch == '(' || ch == ')' || ch > 127) {
			out += String::chr(ch);
		}
	}
	return out.strip_edges().trim_suffix(".zip");
}

String MenuCoreNative::saves_when_text(int64_t p_unix_time, int64_t p_now_unix, int32_t p_bias_minutes) const {
	int64_t offset = (int64_t)p_bias_minutes * 60;
	int64_t local = p_unix_time + offset;
	int64_t now_local = p_now_unix + offset;
	int64_t day = floor_div_i64(local, 86400);
	int64_t today = floor_div_i64(now_local, 86400);
	int64_t sec_of_day = local - day * 86400;
	int32_t hh = (int32_t)(sec_of_day / 3600);
	int32_t mm = (int32_t)((sec_of_day % 3600) / 60);
	char buf[32];
	if (day == today) {
		std::snprintf(buf, sizeof(buf), "Today %02d:%02d", hh, mm);
		return String::utf8(buf);
	}
	if (day == today - 1) {
		std::snprintf(buf, sizeof(buf), "Yesterday %02d:%02d", hh, mm);
		return String::utf8(buf);
	}
	int32_t y = 0, m = 0, d = 0;
	civil_from_days(day, y, m, d);
	std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d", y, m, d, hh, mm);
	return String::utf8(buf);
}

Array MenuCoreNative::saves_sort_entries(const Array &p_folders, const Array &p_saves) const {
	std::vector<Variant> f_vec; // (a sort moves them: dict_set.h)
	f_vec.reserve((size_t)p_folders.size());
	for (int i = 0; i < p_folders.size(); ++i) {
		if (p_folders[i].get_type() == Variant::DICTIONARY) {
			f_vec.push_back(p_folders[i]);
		}
	}
	std::stable_sort(f_vec.begin(), f_vec.end(), [](const Variant &p_a, const Variant &p_b) {
		const Dictionary a = p_a;
		const Dictionary b = p_b;
		return String(a.get("name", "")).naturalnocasecmp_to(String(b.get("name", ""))) < 0;
	});

	std::vector<Variant> s_vec;
	s_vec.reserve((size_t)p_saves.size());
	for (int i = 0; i < p_saves.size(); ++i) {
		if (p_saves[i].get_type() == Variant::DICTIONARY) {
			s_vec.push_back(p_saves[i]);
		}
	}
	std::stable_sort(s_vec.begin(), s_vec.end(), [](const Variant &p_a, const Variant &p_b) {
		const Dictionary a = p_a;
		const Dictionary b = p_b;
		return (int64_t)a.get("modified", 0) > (int64_t)b.get("modified", 0);
	});

	Array out;
	for (const Variant &d : f_vec) {
		out.append(d);
	}
	for (const Variant &d : s_vec) {
		out.append(d);
	}
	return out;
}

Array MenuCoreNative::saves_sort_list(const Array &p_saves) const {
	std::vector<Variant> s_vec;
	s_vec.reserve((size_t)p_saves.size());
	for (int i = 0; i < p_saves.size(); ++i) {
		if (p_saves[i].get_type() == Variant::DICTIONARY) {
			s_vec.push_back(p_saves[i]);
		}
	}
	std::stable_sort(s_vec.begin(), s_vec.end(), [](const Variant &p_a, const Variant &p_b) {
		const Dictionary a = p_a;
		const Dictionary b = p_b;
		return (int64_t)a.get("modified", 0) > (int64_t)b.get("modified", 0);
	});
	Array out;
	for (const Variant &d : s_vec) {
		out.append(d);
	}
	return out;
}

// --- Map Gen -------------------------------------------------------------------------------------

Dictionary MenuCoreNative::map_gen_strip_comments(const Dictionary &p_d) const {
	return strip_comments_rec(p_d, 0);
}

Dictionary MenuCoreNative::map_gen_merged(const Dictionary &p_base, const Dictionary &p_over) const {
	return merged_rec(p_base, p_over, 0);
}

int32_t MenuCoreNative::map_gen_diff_count(const Variant &p_a, const Variant &p_b) const {
	return diff_rec(p_a, p_b, 0);
}

Variant MenuCoreNative::map_gen_get_value(const Dictionary &p_settings, const String &p_path, const Variant &p_fallback) const {
	PackedStringArray parts = p_path.split("/");
	Variant at = p_settings;
	for (int i = 0; i < parts.size(); ++i) {
		if (at.get_type() != Variant::DICTIONARY) {
			return p_fallback;
		}
		Dictionary d = at;
		if (!d.has(parts[i])) {
			return p_fallback;
		}
		at = d[parts[i]];
	}
	return at;
}

void MenuCoreNative::map_gen_set_value(const Dictionary &p_settings, const String &p_path, const Variant &p_value) const {
	PackedStringArray parts = p_path.split("/");
	if (parts.is_empty()) {
		return;
	}
	Dictionary at = p_settings;
	for (int i = 0; i < parts.size() - 1; ++i) {
		String key = parts[i];
		Variant cur = at.get(key, Variant());
		if (cur.get_type() != Variant::DICTIONARY) {
			Dictionary sub;
			at[key] = sub;
			at = sub;
		} else {
			set_dict(at, cur);
		}
	}
	at[parts[parts.size() - 1]] = p_value;
}

Dictionary MenuCoreNative::map_gen_normalize_stored(const Dictionary &p_base, const Variant &p_last) const {
	if (p_last.get_type() != Variant::DICTIONARY) {
		return p_base;
	}
	Dictionary last = p_last;
	Dictionary base_gen = p_base.get("gen", Dictionary());
	Dictionary base_map = p_base.get("map", Dictionary());
	Dictionary known = base_gen.get("autoplace_controls", Dictionary());

	Dictionary last_gen = last.get("gen", Dictionary());
	if (last_gen.has("autoplace_controls") && last_gen["autoplace_controls"].get_type() == Variant::DICTIONARY) {
		Dictionary stored = last_gen["autoplace_controls"];
		Array keys = stored.keys();
		for (int i = 0; i < keys.size(); ++i) {
			if (!known.has(keys[i])) {
				stored.erase(keys[i]);
			}
		}
	}
	Dictionary last_map = last.get("map", Dictionary());
	Dictionary out;
	out["gen"] = merged_rec(base_gen, last_gen, 0);
	out["map"] = merged_rec(base_map, last_map, 0);
	out["preset"] = p_base.get("preset", "default");
	return out;
}

String MenuCoreNative::map_gen_percent(double p_v) const {
	if (!std::isfinite(p_v) || p_v <= 0.0) {
		return "None";
	}
	return String::num_int64(std::llround(p_v * 100.0)) + "%";
}

// --- Core Split ----------------------------------------------------------------------------------

Dictionary MenuCoreNative::core_split_parse_classes(const String &p_text) const {
	Dictionary classes;
	bool many = false;
	PackedStringArray parts = p_text.strip_edges().split(",", false);
	for (int i = 0; i < parts.size(); ++i) {
		String part = parts[i];
		if (part == "many") {
			many = true;
			continue;
		}
		PackedStringArray kv = part.split(":");
		if (kv.size() == 2 && kv[0].is_valid_int() && kv[1].is_valid_int()) {
			int64_t lp = kv[0].to_int();
			if (lp >= 0 && lp < 64) {
				classes[lp] = kv[1].to_int();
			}
		}
	}
	Dictionary res;
	res["classes"] = classes;
	res["many"] = many;
	return res;
}

Dictionary MenuCoreNative::core_split_linux_classes(const Dictionary &p_freqs, double p_small_share) const {
	if (!std::isfinite(p_small_share) || p_small_share <= 0.0) {
		p_small_share = 0.85;
	}
	int64_t top = 0;
	Array vals = p_freqs.values();
	for (int i = 0; i < vals.size(); ++i) {
		top = std::max<int64_t>(top, (int64_t)vals[i]);
	}
	Dictionary out;
	Array keys = p_freqs.keys();
	for (int i = 0; i < keys.size(); ++i) {
		int64_t cpu = (int64_t)keys[i];
		double freq = (double)p_freqs[keys[i]];
		out[cpu] = (std::isfinite(freq) && freq >= (double)top * p_small_share) ? 1 : 0;
	}
	return out;
}

Dictionary MenuCoreNative::core_split_mask(const Dictionary &p_classes, bool p_many) const {
	int64_t all = 0;
	Array keys = p_classes.keys();
	for (int i = 0; i < keys.size(); ++i) {
		int64_t lp = (int64_t)keys[i];
		if (lp >= 0 && lp < 63) {
			all |= (int64_t(1) << lp);
		}
	}
	auto make_res = [](bool ok, int64_t big, int64_t all_m, const String &why) -> Dictionary {
		Dictionary d;
		d["ok"] = ok;
		d["big"] = big;
		d["all"] = all_m;
		d["why"] = why;
		return d;
	};
	if (p_many) {
		return make_res(false, 0, all, "more than 64 logical CPUs");
	}
	if (p_classes.is_empty()) {
		return make_res(false, 0, all, "no CPU information");
	}
	int64_t top = -1;
	std::unordered_set<int64_t> kinds;
	for (int i = 0; i < keys.size(); ++i) {
		int64_t c = (int64_t)p_classes[keys[i]];
		top = std::max(top, c);
		kinds.insert(c);
	}
	if (kinds.size() < 2) {
		return make_res(false, 0, all, "one core class (not a hybrid CPU)");
	}
	int64_t big = 0;
	int32_t n = 0;
	for (int i = 0; i < keys.size(); ++i) {
		int64_t lp = (int64_t)keys[i];
		if ((int64_t)p_classes[keys[i]] == top && lp >= 0 && lp < 63) {
			big |= (int64_t(1) << lp);
			++n;
		}
	}
	if (n < 2) {
		return make_res(false, big, all, "only one big core");
	}
	return make_res(true, big, all, "");
}

bool MenuCoreNative::core_split_watch_step(const Dictionary &p_w, double p_now, bool p_ready, int64_t p_tick,
		double p_ups_floor, double p_ups_low_sec, double p_ups_grace_sec, double p_ups_window_sec) const {
	Dictionary w = p_w;
	if (!p_ready || !std::isfinite(p_now)) {
		w.clear();
		return false;
	}
	if (!w.has("ready_at")) {
		w["ready_at"] = p_now;
		w["times"] = Array();
		w["ticks"] = Array();
	}
	Array times = w["times"];
	Array ticks = w["ticks"];
	times.append(p_now);
	ticks.append(p_tick);
	while (times.size() > 2 && p_now - (double)times[0] > p_ups_window_sec) {
		times.remove_at(0);
		ticks.remove_at(0);
	}
	double span = p_now - (double)times[0];
	if (p_now - (double)w["ready_at"] < p_ups_grace_sec || span < 1.0) {
		return false;
	}
	int64_t moved = (int64_t)ticks[ticks.size() - 1] - (int64_t)ticks[0];
	double ups = (double)moved / span;
	w["ups"] = ups;
	if (moved <= 0 || ups >= p_ups_floor) {
		w.erase("low_since");
		return false;
	}
	if (!w.has("low_since")) {
		w["low_since"] = p_now;
	}
	return (p_now - (double)w["low_since"]) >= p_ups_low_sec;
}

// --- Paths & Settings ----------------------------------------------------------------------------

String MenuCoreNative::paths_read_data_dir(const String &p_exe) const {
	String bin = p_exe.get_base_dir();
	if (bin.ends_with("Contents/MacOS")) {
		return bin.path_join("../data").simplify_path();
	}
	return bin.path_join("../../data").simplify_path();
}

String MenuCoreNative::paths_absolute(const String &p_path, const String &p_repo_dir) const {
	String p = p_path.strip_edges().replace("\\", "/");
	if (p.is_relative_path()) {
		p = p_repo_dir.path_join(p);
	}
	return p.simplify_path();
}

bool MenuCoreNative::paths_parse_config_path_cfg(const String &p_text) const {
	PackedStringArray lines = p_text.split("\n");
	for (int i = 0; i < lines.size(); ++i) {
		if (lines[i].strip_edges() == "use-system-read-write-data-directories=false") {
			return true;
		}
	}
	return false;
}

int32_t MenuCoreNative::settings_worker_threads_cap(int32_t p_cores, const String &p_raw_arg) const {
	String raw = p_raw_arg.strip_edges().to_lower();
	if (raw == "all" || raw == "-1") {
		return -1;
	}
	int32_t safe_cores = std::max<int32_t>(1, p_cores);
	if (raw.is_valid_int()) {
		return std::clamp<int32_t>((int32_t)raw.to_int(), 1, safe_cores);
	}
	if (p_cores <= 2) {
		return 1;
	}
	return std::clamp<int32_t>(p_cores - std::max<int32_t>(2, p_cores / 3), 1, 16);
}

String MenuCoreNative::settings_recommended_preset(int32_t p_cores, const String &p_adapter,
		double p_fps, double p_ups, const String &p_now) const {
	static const char *ORDER[] = {"low", "medium", "high", "ultra"};
	String name = p_adapter.to_lower();
	bool integrated = name.contains("intel") || name.contains("uhd") || name.contains("iris") ||
			(name.contains("radeon") && !name.contains("rx")) || name.contains("vega") || name.contains("llvmpipe");
	bool big = name.contains("rtx 40") || name.contains("rtx 50") || name.contains("rx 7") || name.contains("rx 9");
	// The Steam Deck's built-in GPU as Linux names it ("AMD Custom GPU 0405 (RADV VANGOGH)"; its OLED's code name is
	// sephiroth): neither "radeon" nor "vega" is in it, and its four cores with eight threads gave High.
	bool deck = name.contains("vangogh") || name.contains("sephiroth");
	int32_t pick = 2;
	if (deck) {
		pick = 0;
	} else if (integrated) {
		pick = (p_cores >= 8) ? 1 : 0;
	} else if (p_cores < 8) {
		pick = 1;
	} else if (big && p_cores >= 16) {
		pick = 3;
	}
	if (std::isfinite(p_fps) && p_fps > 0.0) {
		for (int32_t i = 0; i < 4; ++i) {
			if (p_now == ORDER[i]) {
				pick = i;
				break;
			}
		}
		if (p_fps < 50.0) {
			pick -= (p_fps < 35.0) ? 2 : 1;
		} else if (p_fps > 90.0 && std::isfinite(p_ups) && p_ups >= 59.0) {
			pick += 1;
		}
		if (std::isfinite(p_ups) && p_ups > 0.0 && p_ups < 57.0) {
			pick -= 1;
		}
	}
	return String(ORDER[std::clamp<int32_t>(pick, 0, 3)]);
}

bool MenuCoreNative::settings_recommended_merged_materials(const String &p_adapter, double p_frame_ms, double p_gpu_ms) const {
	String name = p_adapter.to_lower();
	bool big = name.contains("rtx 40") || name.contains("rtx 50") || name.contains("rx 7") || name.contains("rx 9");
	if (!big || name.contains("laptop")) {
		return false;
	}
	if (!std::isfinite(p_frame_ms) || p_frame_ms <= 0.0) {
		return true;
	}
	if (!std::isfinite(p_gpu_ms)) {
		return false;
	}
	return p_gpu_ms < p_frame_ms * 0.7;
}

int32_t MenuCoreNative::settings_models_cap(const Variant &p_value, int32_t p_all_threshold) const {
	int32_t v = (int32_t)p_value;
	return (v >= p_all_threshold) ? -1 : std::max<int32_t>(v, 0);
}

Vector2i MenuCoreNative::settings_parse_resolution(const String &p_res) const {
	return parse_resolution_helper(p_res);
}

double MenuCoreNative::settings_resolution_ratio(const String &p_res, const Vector2i &p_monitor) const {
	Vector2i wanted = parse_resolution_helper(p_res);
	if (wanted == Vector2i() || p_monitor.x <= 0 || p_monitor.y <= 0) {
		return 1.0;
	}
	return std::min(1.0, std::max((double)wanted.x / (double)p_monitor.x, (double)wanted.y / (double)p_monitor.y));
}

double MenuCoreNative::settings_render_scale_for(double p_render_scale, double p_ratio) const {
	double rs = std::isfinite(p_render_scale) ? std::clamp(p_render_scale, 0.25, 2.0) : 1.0;
	double rt = std::isfinite(p_ratio) ? p_ratio : 1.0;
	return std::clamp(rs * rt, 0.1, 2.0);
}

Array MenuCoreNative::settings_resolution_choices(const Vector2i &p_monitor, bool p_full_screen, bool p_old_res,
		const Vector2i &p_default_size, const Array &p_resolutions, const String &p_current) const {
	Array choices;
	String mul = String::utf8(" \xc3\x97 ");
	if (p_full_screen && !p_old_res) {
		Array entry;
		entry.append(String::num_int64(p_monitor.x) + mul + String::num_int64(p_monitor.y));
		entry.append(String::num_int64(p_monitor.x) + "x" + String::num_int64(p_monitor.y));
		choices.append(entry);
		return choices;
	}
	Array def_entry;
	if (p_full_screen) {
		def_entry.append(String::num_int64(p_monitor.x) + mul + String::num_int64(p_monitor.y) + " (default)");
	} else {
		def_entry.append(String::num_int64(p_default_size.x) + mul + String::num_int64(p_default_size.y) + " (default)");
	}
	def_entry.append("");
	choices.append(def_entry);

	Array listed = p_resolutions.duplicate();
	String native = String::num_int64(p_monitor.x) + "x" + String::num_int64(p_monitor.y);
	if (!p_full_screen && !listed.has(native)) {
		listed.append(native);
	}
	for (int i = 0; i < listed.size(); ++i) {
		String rs = String(listed[i]);
		Vector2i size = parse_resolution_helper(rs);
		if (size.x <= p_monitor.x && size.y <= p_monitor.y &&
				(!p_full_screen || settings_resolution_ratio(rs, p_monitor) < 1.0)) {
			Array entry;
			entry.append(String::num_int64(size.x) + mul + String::num_int64(size.y));
			entry.append(rs);
			choices.append(entry);
		}
	}
	Vector2i real = parse_resolution_helper(p_current);
	String def_str = String::num_int64(p_default_size.x) + "x" + String::num_int64(p_default_size.y);
	if (!p_full_screen && real != Vector2i() && p_current != def_str) {
		bool listed_now = false;
		for (int i = 0; i < choices.size(); ++i) {
			Array c = choices[i];
			if (String(c[1]) == p_current) {
				listed_now = true;
				break;
			}
		}
		if (!listed_now) {
			Array entry;
			entry.append(String::num_int64(real.x) + mul + String::num_int64(real.y));
			entry.append(p_current);
			choices.append(entry);
		}
	}
	return choices;
}

Dictionary MenuCoreNative::settings_followed(const String &p_was, const Vector2i &p_size, bool p_windowed,
		const Vector2i &p_default_size, bool p_has_stash) const {
	String value = String::num_int64(p_size.x) + "x" + String::num_int64(p_size.y);
	if (p_windowed && p_size == p_default_size) {
		value = "";
	}
	Dictionary out;
	if (p_was == value) {
		out["change"] = false;
		return out;
	}
	out["change"] = true;
	out["value"] = value;
	out["stash"] = (!p_windowed && !p_has_stash);
	return out;
}

String MenuCoreNative::settings_render_size_note(const Vector2i &p_output, const Vector2i &p_drawn, const String &p_who) const {
	if (p_output.x <= 0 || p_output.y <= 0 || p_drawn.x <= 0 || p_drawn.y <= 0) {
		return "";
	}
	int64_t pct = std::llround(100.0 * (double)p_drawn.y / (double)p_output.y);
	String prefix = p_who.is_empty() ? String("Draws") : (p_who + String(" draws"));
	String mul = String::utf8(" \xc3\x97 ");
	return prefix + " " + String::num_int64(p_drawn.x) + mul + String::num_int64(p_drawn.y) +
			" (" + String::num_int64(pct) + "%)";
}

// --- Front-End / Settings Window / Model Packs Window --------------------------------------------

Array MenuCoreNative::front_end_parse_address(const String &p_text) const {
	String text = p_text.strip_edges();
	String host = "127.0.0.1";
	String port_text;
	if (text.begins_with("[")) {
		host = text.get_slice("]", 0).trim_prefix("[");
		port_text = text.get_slice("]", 1).trim_prefix(":");
		if (port_text.is_empty()) {
			port_text = "34200";
		}
	} else if (text.count(":") == 1) {
		host = text.get_slice(":", 0);
		port_text = text.get_slice(":", 1);
	} else if (text.count(":") > 1) {
		host = text;
		port_text = "34200";
	} else if (text.is_valid_int()) {
		port_text = text;
	} else {
		host = text;
		port_text = "34200";
	}
	if (!port_text.is_valid_int() || host.contains(" ")) {
		return Array();
	}
	int64_t port = port_text.to_int();
	if (port <= 0 || port > 65535) {
		return Array();
	}
	if (host.is_empty() || host.to_lower() == "localhost") {
		host = "127.0.0.1";
	}
	Array out;
	out.append(host);
	out.append(port);
	return out;
}

String MenuCoreNative::settings_wrap_tooltip(const String &p_text, int32_t p_max_chars) const {
	int32_t max_chars = std::max<int32_t>(8, p_max_chars);
	String s = p_text.strip_edges();
	if (s.is_empty()) {
		return "";
	}
	if (s.contains("|")) {
		String short_s = s.get_slice("|", 0).strip_edges();
		String full_s = s.get_slice("|", 1).strip_edges();
		s = full_s.is_empty() ? short_s : full_s;
	}
	if (s.is_empty()) {
		return "";
	}
	PackedStringArray out;
	PackedStringArray paras = s.split("\n");
	for (int pi = 0; pi < paras.size(); ++pi) {
		String clean = paras[pi].strip_edges();
		if (clean.is_empty()) {
			continue;
		}
		PackedStringArray words = clean.split(" ", false);
		String line;
		for (int wi = 0; wi < words.size(); ++wi) {
			String word = words[wi];
			if (line.is_empty()) {
				line = word;
			} else if (line.length() + 1 + word.length() <= max_chars) {
				line += " " + word;
			} else {
				out.append(line);
				line = word;
			}
		}
		if (!line.is_empty()) {
			out.append(line);
		}
	}
	return String("\n").join(out);
}

String MenuCoreNative::settings_format_numeric(double p_v, double p_step) const {
	if (!std::isfinite(p_v)) {
		return "0";
	}
	double clean_v = (std::abs(p_v) < 0.000001) ? 0.0 : p_v;
	int32_t decs = 0;
	if (std::isfinite(p_step) && p_step > 0.0) {
		while (decs < 4) {
			double scaled = p_step * std::pow(10.0, (double)decs);
			if (std::abs(scaled - std::round(scaled)) <= 0.001) {
				break;
			}
			++decs;
		}
	} else {
		decs = 3;
	}
	if (decs == 0) {
		return String::num_int64(std::llround(clean_v));
	}
	String txt = String::num(clean_v, decs);
	if (txt.contains(".")) {
		txt = txt.rstrip("0").rstrip(".");
	}
	return (txt == "-0" || txt.is_empty()) ? String("0") : txt;
}

double MenuCoreNative::settings_parse_slider_input(const String &p_raw, double p_from, double p_to,
		double p_step, double p_display_scale, bool p_allow_all) const {
	const double nan_val = std::numeric_limits<double>::quiet_NaN();
	if (!std::isfinite(p_from) || !std::isfinite(p_to) || p_from > p_to) {
		return nan_val;
	}
	String lower = p_raw.strip_edges().to_lower();
	if (lower.is_empty()) {
		return nan_val;
	}
	if (p_from <= 0.0 && (lower == "off" || lower == "icons" || lower == "icons only")) {
		return p_from;
	}
	if (p_allow_all && lower == "all") {
		return p_to;
	}
	String cleaned = lower;
	static const char *SUFFIXES[] = {
		"px per tile", "chunks", "chunk", "tiles", "tile",
		"\xc2\xb0/s", "ms", "%", "\xc2\xb0", "\xc3\x97", "px", "x", "s"
	};
	bool stripped = true;
	int32_t guard = 0;
	while (stripped && guard < 32) {
		++guard;
		stripped = false;
		cleaned = cleaned.strip_edges();
		for (const char *suf_c : SUFFIXES) {
			String suf = String::utf8(suf_c);
			if (cleaned.ends_with(suf)) {
				cleaned = cleaned.substr(0, cleaned.length() - suf.length()).strip_edges();
				stripped = true;
				break;
			}
		}
	}
	cleaned = cleaned.replace(",", "");
	if (cleaned.is_empty() || !cleaned.is_valid_float()) {
		return nan_val;
	}
	double parsed = cleaned.to_float();
	if (!std::isfinite(parsed)) {
		return nan_val;
	}
	double scale = (std::isfinite(p_display_scale) && p_display_scale > 0.0) ? p_display_scale : 1.0;
	double val = std::clamp(parsed / scale, p_from, p_to);
	if (std::isfinite(p_step) && p_step > 0.0) {
		double snapped = std::round((val - p_from) / p_step) * p_step;
		val = std::clamp(p_from + snapped, p_from, p_to);
	}
	return val;
}

String MenuCoreNative::settings_slug(const String &p_text) const {
	String s = p_text.strip_edges().to_lower();
	String out;
	for (int i = 0; i < s.length(); ++i) {
		char32_t ch = s[i];
		if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_') {
			out += String::chr(ch);
		} else if (ch == ' ' || ch == '/' || ch == ':') {
			out += "_";
		}
	}
	return out.is_empty() ? String("general") : out;
}

Array MenuCoreNative::packs_connection_shapes(const String &p_fam, const Array &p_names) const {
	static const char *CROSS_SHAPES[] = {"straight-horizontal", "corner-up-right", "t-up", "cross"};
	static const char *NESW_SHAPES[] = {"ew", "ne", "new", "nesw"};
	if (p_names.has(p_fam + String("-cross"))) {
		Array out;
		for (const char *s : CROSS_SHAPES) {
			out.append(String(s));
		}
		return out;
	}
	if (p_names.has(p_fam + String("-nesw"))) {
		Array out;
		for (const char *s : NESW_SHAPES) {
			out.append(String(s));
		}
		return out;
	}
	return Array();
}

Array MenuCoreNative::packs_picker_variants(const String &p_fam, const Array &p_names) const {
	Array shapes = packs_connection_shapes(p_fam, p_names);
	if (!shapes.is_empty()) {
		Array out;
		if (p_names.has(p_fam)) {
			out.append(p_fam);
		}
		for (int i = 0; i < shapes.size(); ++i) {
			String cand = p_fam + String("-") + String(shapes[i]);
			if (p_names.has(cand)) {
				out.append(cand);
			}
		}
		return out;
	}
	if (!p_fam.ends_with("transport-belt")) {
		return p_names;
	}
	Array out;
	String s_start = p_fam + String("-start");
	String s_end = p_fam + String("-end");
	for (int i = 0; i < p_names.size(); ++i) {
		String n = String(p_names[i]);
		if (n != s_start && n != s_end) {
			out.append(n);
		}
	}
	return out;
}

String MenuCoreNative::packs_variant_label(const String &p_fam, const String &p_name) const {
	if (p_name.contains("|")) {
		static const char *DIRS[] = {"North", "East", "South", "West"};
		int64_t q = p_name.get_slice("|", 1).to_int() / 4;
		int64_t idx = ((q % 4) + 4) % 4;
		return String(DIRS[idx]);
	}
	if (p_name == p_fam) {
		return "Main model";
	}
	if (p_name.begins_with("inserter-arm-")) {
		int64_t cnt = p_name.get_slice_count("-");
		return "Arm (" + p_name.get_slice("-", cnt - 1) + ")";
	}
	String rest = p_name.begins_with(p_fam + String("-")) ? p_name.substr(p_fam.length() + 1) : p_name;
	// Connection labels
	struct ConnPair {
		const char *k;
		const char *v;
	};
	static const ConnPair CROSS_LABELS[] = {
		{"straight-horizontal", "Straight"},
		{"corner-up-right", "Corner"},
		{"t-up", "T"},
		{"cross", "Cross"},
	};
	for (const ConnPair &cp : CROSS_LABELS) {
		if (rest == cp.k) {
			return String(cp.v);
		}
	}
	if (p_fam.ends_with("wall")) {
		static const ConnPair NESW_LABELS[] = {
			{"ew", "Straight"},
			{"ne", "Corner"},
			{"new", "T"},
			{"nesw", "Cross"},
		};
		for (const ConnPair &cp : NESW_LABELS) {
			if (rest == cp.k) {
				return String(cp.v);
			}
		}
	}
	if (rest == "wet") return "Wet (fluid)";
	if (rest == "start") return "Start piece";
	if (rest == "end") return "End piece";
	if (rest == "input" || rest == "entrance") return "Entrance";
	if (rest == "output" || rest == "exit") return "Exit";

	PackedStringArray parts = rest.split("-", false);
	PackedStringArray words;
	for (int i = 0; i < parts.size(); ++i) {
		String w = parts[i];
		if (w == "n") words.append("north");
		else if (w == "e") words.append("east");
		else if (w == "s") words.append("south");
		else if (w == "w") words.append("west");
		else words.append(w);
	}
	String text = String(" ").join(words);
	if (text.is_empty()) {
		return "";
	}
	return text.substr(0, 1).to_upper() + text.substr(1);
}

String MenuCoreNative::packs_credit_line(const Dictionary &p_p) const {
	Dictionary info = p_p.get("info", Dictionary());
	String credit = String(info.get("credit", "")).strip_edges();
	if (!credit.is_empty()) {
		return credit;
	}
	String author = String(info.get("author", "")).strip_edges();
	String licence = String(info.get("licence", "")).strip_edges();
	String copy_sym = String::utf8("\xc2\xa9");
	if (licence.begins_with(copy_sym)) {
		if (author.is_empty()) {
			return licence.get_slice(",", 0).get_slice(";", 0);
		}
		String suffix = licence.to_lower().contains("permission")
				? String::utf8(" \xc2\xb7 used with permission")
				: String();
		return copy_sym + " " + author + suffix;
	}
	PackedStringArray parts;
	if (!author.is_empty()) {
		parts.append(author);
	}
	if (!licence.is_empty() && licence.length() <= 32) {
		parts.append(licence);
	}
	return String::utf8(" \xc2\xb7 ").join(parts);
}

Array MenuCoreNative::packs_filter_items(const Array &p_list, const String &p_filter) const {
	Array names;
	for (int i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary entry = p_list[i];
		String item = String(entry.get("name", ""));
		if (p_filter.is_empty() || item.contains(p_filter) || pretty_name(item).to_lower().contains(p_filter)) {
			names.append(item);
		}
	}
	return names;
}

Array MenuCoreNative::packs_filter_keys(const PackedStringArray &p_keys, const String &p_filter, bool p_icon_mode) const {
	Array names;
	for (int i = 0; i < p_keys.size(); ++i) {
		String key = p_keys[i];
		if (p_filter.is_empty() || key.contains(p_filter)) {
			names.append(key);
			continue;
		}
		String label = p_icon_mode ? icon_label_helper(key) : pretty_name(key);
		if (label.to_lower().contains(p_filter)) {
			names.append(key);
		}
	}
	return names;
}

#ifdef _WIN32
static String system_error() {
	const DWORD code = GetLastError();
	wchar_t text[512] = { 0 };
	DWORD n = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code, 0, text, 511, nullptr);
	while (n > 0 && (text[n - 1] == L'\r' || text[n - 1] == L'\n' || text[n - 1] == L' ')) {
		text[--n] = 0;
	}
	return n > 0 ? String(text) : String("error ") + String::num_int64((int64_t)code);
}

// Paths over 260 characters need the \\?\ form, which takes back slashes only.
static Char16String system_path(const String &p_path) {
	String path = p_path.replace("/", "\\");
	if (path.length() > 240 && !path.begins_with("\\\\")) {
		path = String("\\\\?\\") + path;
	}
	return path.utf16();
}

String MenuCoreNative::file_replace(const String &p_from, const String &p_to) const {
	const Char16String from = system_path(p_from);
	const Char16String to = system_path(p_to);
	if (MoveFileExW((const wchar_t *)from.get_data(), (const wchar_t *)to.get_data(),
				MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
		return String();
	}
	return system_error();
}

String MenuCoreNative::file_flush(const String &p_path) const {
	const Char16String path = system_path(p_path);
	HANDLE h = CreateFileW((const wchar_t *)path.get_data(), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
			OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
	if (h == INVALID_HANDLE_VALUE) {
		return system_error();
	}
	const String said = FlushFileBuffers(h) ? String() : system_error();
	CloseHandle(h);
	return said;
}

String MenuCoreNative::file_move(const String &p_from, const String &p_to) const {
	const Char16String from = system_path(p_from);
	const Char16String to = system_path(p_to);
	// Neither MOVEFILE_REPLACE_EXISTING nor MOVEFILE_COPY_ALLOWED.
	if (!MoveFileExW((const wchar_t *)from.get_data(), (const wchar_t *)to.get_data(), MOVEFILE_WRITE_THROUGH)) {
		switch (GetLastError()) {
			case ERROR_ALREADY_EXISTS:
			case ERROR_FILE_EXISTS:
				return "there";
			case ERROR_NOT_SAME_DEVICE:
				return "drive";
			default:
				return system_error();
		}
	}
	file_flush(p_to); // (its new name goes to the disk with it)
	return String();
}

String MenuCoreNative::file_times(const String &p_from, const String &p_to) const {
	const Char16String from = system_path(p_from);
	const Char16String to = system_path(p_to);
	const DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
	HANDLE h = CreateFileW((const wchar_t *)from.get_data(), FILE_READ_ATTRIBUTES, share, nullptr, OPEN_EXISTING, 0, nullptr);
	if (h == INVALID_HANDLE_VALUE) {
		return system_error();
	}
	FILETIME written;
	String said = GetFileTime(h, nullptr, nullptr, &written) ? String() : system_error();
	CloseHandle(h);
	if (!said.is_empty()) {
		return said;
	}
	h = CreateFileW((const wchar_t *)to.get_data(), FILE_WRITE_ATTRIBUTES, share, nullptr, OPEN_EXISTING, 0, nullptr);
	if (h == INVALID_HANDLE_VALUE) {
		return system_error();
	}
	said = SetFileTime(h, nullptr, nullptr, &written) ? String() : system_error();
	CloseHandle(h);
	return said;
}

String MenuCoreNative::file_id(const String &p_path) const {
	const Char16String path = system_path(p_path);
	HANDLE h = CreateFileW((const wchar_t *)path.get_data(), FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
			nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr); // (the flag: folders too)
	if (h == INVALID_HANDLE_VALUE) {
		return String();
	}
	String id;
	FILE_ID_INFO info;
	BY_HANDLE_FILE_INFORMATION old;
	if (GetFileInformationByHandleEx(h, FileIdInfo, &info, sizeof(info))) {
		id = String::num_uint64((uint64_t)info.VolumeSerialNumber, 16) + ":";
		for (int i = 0; i < 16; i++) {
			id += String::num_uint64(info.FileId.Identifier[i], 16).lpad(2, "0");
		}
	} else if (GetFileInformationByHandle(h, &old)) { // (FAT, some network drives)
		id = String::num_uint64(old.dwVolumeSerialNumber, 16) + ":" + String::num_uint64(((uint64_t)old.nFileIndexHigh << 32) | old.nFileIndexLow, 16);
	}
	CloseHandle(h);
	return id;
}

bool MenuCoreNative::file_in_cloud(const String &p_path) const {
	const Char16String path = system_path(p_path);
	const DWORD is = GetFileAttributesW((const wchar_t *)path.get_data());
	// Offline, recall on open, recall on data access. (By number: older headers lack the last two.)
	return is != INVALID_FILE_ATTRIBUTES && (is & (0x1000 | 0x40000 | 0x400000)) != 0;
}

String MenuCoreNative::link_make(const String &p_link, const String &p_target) const {
	const Char16String link = system_path(p_link);
	// What a junction holds: the target twice, as the system opens it (\??\C:\...) and as it is shown.
	const Char16String shown = p_target.replace("/", "\\").trim_suffix("\\").utf16();
	const Char16String opened = (String("\\??\\") + String::utf16(shown.get_data())).utf16();
	const size_t shown_bytes = (size_t)shown.length() * 2;
	const size_t opened_bytes = (size_t)opened.length() * 2;
	// Tag, data length, reserved; then the four offsets and lengths, and the two texts, each with its end.
	const size_t data_bytes = 8 + opened_bytes + 2 + shown_bytes + 2;
	if (8 + data_bytes > MAXIMUM_REPARSE_DATA_BUFFER_SIZE) {
		return "the folder's path is too long";
	}
	std::vector<uint8_t> buffer(8 + data_bytes, 0);
	const DWORD tag = IO_REPARSE_TAG_MOUNT_POINT;
	const uint16_t head[6] = { (uint16_t)data_bytes, 0, 0, (uint16_t)opened_bytes, (uint16_t)(opened_bytes + 2), (uint16_t)shown_bytes };
	std::memcpy(buffer.data(), &tag, 4);
	std::memcpy(buffer.data() + 4, head, sizeof(head));
	std::memcpy(buffer.data() + 16, opened.get_data(), opened_bytes);
	std::memcpy(buffer.data() + 16 + opened_bytes + 2, shown.get_data(), shown_bytes);
	if (!CreateDirectoryW((const wchar_t *)link.get_data(), nullptr)) {
		return system_error();
	}
	HANDLE h = CreateFileW((const wchar_t *)link.get_data(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
			FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, nullptr);
	String said;
	if (h == INVALID_HANDLE_VALUE) {
		said = system_error();
	} else {
		DWORD back = 0;
		if (!DeviceIoControl(h, FSCTL_SET_REPARSE_POINT, buffer.data(), (DWORD)buffer.size(), nullptr, 0, &back, nullptr)) {
			said = system_error();
		}
		CloseHandle(h);
	}
	if (!said.is_empty()) {
		RemoveDirectoryW((const wchar_t *)link.get_data()); // the empty folder made above
	}
	return said;
}
#else
static String flush_path(const char *p_path, int p_flags) {
	const int fd = ::open(p_path, p_flags);
	if (fd < 0) {
		return String(std::strerror(errno));
	}
#ifdef F_FULLFSYNC
	int done = ::fcntl(fd, F_FULLFSYNC); // macOS: fsync alone leaves it in the drive's memory
	if (done != 0) {
		done = ::fsync(fd);
	}
#else
	const int done = ::fsync(fd);
#endif
	const String said = done == 0 ? String() : String(std::strerror(errno));
	::close(fd);
	return said;
}

String MenuCoreNative::file_replace(const String &p_from, const String &p_to) const {
	const CharString from = p_from.utf8();
	const CharString to = p_to.utf8();
	if (std::rename(from.get_data(), to.get_data()) != 0) {
		return String(std::strerror(errno));
	}
	const CharString dir = p_to.get_base_dir().utf8();
	flush_path(dir.get_data(), O_RDONLY); // the new name itself; some file systems can't, and the file is whole
	return String();
}

String MenuCoreNative::file_flush(const String &p_path) const {
	const CharString path = p_path.utf8();
	return flush_path(path.get_data(), O_RDONLY);
}

String MenuCoreNative::file_move(const String &p_from, const String &p_to) const {
	const CharString from = p_from.utf8();
	const CharString to = p_to.utf8();
#ifdef __APPLE__
	int done = ::renamex_np(from.get_data(), to.get_data(), RENAME_EXCL);
#else
	int done = (int)::syscall(SYS_renameat2, AT_FDCWD, from.get_data(), AT_FDCWD, to.get_data(), 1u /* RENAME_NOREPLACE */);
#endif
	if (done != 0 && (errno == ENOSYS || errno == EINVAL || errno == ENOTSUP || errno == EOPNOTSUPP)) {
		// A file system that can't: a second name for the same file, which is refused where there is one, and then the first name goes.
		done = ::link(from.get_data(), to.get_data());
		if (done == 0 && ::unlink(from.get_data()) != 0) {
			const String said = std::strerror(errno);
			::unlink(to.get_data());
			return said;
		}
	}
	if (done != 0) {
		return errno == EEXIST ? String("there") : errno == EXDEV ? String("drive") : String(std::strerror(errno));
	}
	const CharString into = p_to.get_base_dir().utf8();
	const CharString out_of = p_from.get_base_dir().utf8();
	flush_path(into.get_data(), O_RDONLY); // (the new name first)
	flush_path(out_of.get_data(), O_RDONLY);
	return String();
}

String MenuCoreNative::file_times(const String &p_from, const String &p_to) const {
	const CharString from = p_from.utf8();
	const CharString to = p_to.utf8();
	struct stat was;
	if (::stat(from.get_data(), &was) != 0) {
		return String(std::strerror(errno));
	}
	struct timespec times[2];
	times[0].tv_sec = 0;
	times[0].tv_nsec = UTIME_OMIT;
#ifdef __APPLE__
	times[1] = was.st_mtimespec;
#else
	times[1] = was.st_mtim;
#endif
	return ::utimensat(AT_FDCWD, to.get_data(), times, 0) == 0 ? String() : String(std::strerror(errno));
}

String MenuCoreNative::file_id(const String &p_path) const {
	const CharString path = p_path.utf8();
	struct stat is;
	if (::stat(path.get_data(), &is) != 0) {
		return String();
	}
	return String::num_uint64((uint64_t)is.st_dev, 16) + ":" + String::num_uint64((uint64_t)is.st_ino, 16);
}

bool MenuCoreNative::file_in_cloud(const String &p_path) const {
#ifdef __APPLE__
	const CharString path = p_path.utf8();
	struct stat is;
	return ::stat(path.get_data(), &is) == 0 && (is.st_flags & 0x40000000) != 0; // SF_DATALESS
#else
	return false;
#endif
}

String MenuCoreNative::link_make(const String &p_link, const String &p_target) const {
	const CharString link = p_link.utf8();
	const CharString target = p_target.utf8();
	return ::symlink(target.get_data(), link.get_data()) == 0 ? String() : String(std::strerror(errno));
}
#endif

void MenuCoreNative::_bind_methods() {
	// RCON
	ClassDB::bind_method(D_METHOD("rcon_encode_packet", "id", "kind", "body"), &MenuCoreNative::rcon_encode_packet);
	ClassDB::bind_method(D_METHOD("rcon_try_pop_packet", "buffer"), &MenuCoreNative::rcon_try_pop_packet);
	ClassDB::bind_method(D_METHOD("rcon_parse_relay_header", "buffer"), &MenuCoreNative::rcon_parse_relay_header);

	// Factorio settings
	ClassDB::bind_method(D_METHOD("factorio_parse_ini", "text"), &MenuCoreNative::factorio_parse_ini);
	ClassDB::bind_method(D_METHOD("factorio_values_from", "text"), &MenuCoreNative::factorio_values_from);

	// Mod choices
	ClassDB::bind_method(D_METHOD("mod_parse_states", "zenith_mods_json", "mod_list_json"), &MenuCoreNative::mod_parse_states);
	ClassDB::bind_method(D_METHOD("mod_newer_version", "a", "b"), &MenuCoreNative::mod_newer_version);
	ClassDB::bind_method(D_METHOD("mod_highest_version", "versions"), &MenuCoreNative::mod_highest_version);
	ClassDB::bind_method(D_METHOD("mod_parse_dependencies", "deps"), &MenuCoreNative::mod_parse_dependencies);
	ClassDB::bind_method(D_METHOD("mod_scan_folder_names", "files", "dirs", "dir_infos", "mods_dir"), &MenuCoreNative::mod_scan_folder_names);
	ClassDB::bind_method(D_METHOD("mod_resolve_add_to", "running", "wanted", "have", "infos"), &MenuCoreNative::mod_resolve_add_to);

	// Saves
	ClassDB::bind_method(D_METHOD("saves_clean_name", "name"), &MenuCoreNative::saves_clean_name);
	ClassDB::bind_method(D_METHOD("saves_when_text", "unix_time", "now_unix", "bias_minutes"), &MenuCoreNative::saves_when_text);
	ClassDB::bind_method(D_METHOD("saves_sort_entries", "folders", "saves"), &MenuCoreNative::saves_sort_entries);
	ClassDB::bind_method(D_METHOD("saves_sort_list", "saves"), &MenuCoreNative::saves_sort_list);
	ClassDB::bind_method(D_METHOD("file_replace", "from", "to"), &MenuCoreNative::file_replace);
	ClassDB::bind_method(D_METHOD("file_flush", "path"), &MenuCoreNative::file_flush);
	ClassDB::bind_method(D_METHOD("file_move", "from", "to"), &MenuCoreNative::file_move);
	ClassDB::bind_method(D_METHOD("file_times", "from", "to"), &MenuCoreNative::file_times);
	ClassDB::bind_method(D_METHOD("file_id", "path"), &MenuCoreNative::file_id);
	ClassDB::bind_method(D_METHOD("file_in_cloud", "path"), &MenuCoreNative::file_in_cloud);
	ClassDB::bind_method(D_METHOD("link_make", "link", "target"), &MenuCoreNative::link_make);

	// Map gen
	ClassDB::bind_method(D_METHOD("map_gen_strip_comments", "d"), &MenuCoreNative::map_gen_strip_comments);
	ClassDB::bind_method(D_METHOD("map_gen_merged", "base", "over"), &MenuCoreNative::map_gen_merged);
	ClassDB::bind_method(D_METHOD("map_gen_diff_count", "a", "b"), &MenuCoreNative::map_gen_diff_count);
	ClassDB::bind_method(D_METHOD("map_gen_get_value", "settings", "path", "fallback"), &MenuCoreNative::map_gen_get_value);
	ClassDB::bind_method(D_METHOD("map_gen_set_value", "settings", "path", "value"), &MenuCoreNative::map_gen_set_value);
	ClassDB::bind_method(D_METHOD("map_gen_normalize_stored", "base", "last"), &MenuCoreNative::map_gen_normalize_stored);
	ClassDB::bind_method(D_METHOD("map_gen_percent", "v"), &MenuCoreNative::map_gen_percent);

	// Core split
	ClassDB::bind_method(D_METHOD("core_split_parse_classes", "text"), &MenuCoreNative::core_split_parse_classes);
	ClassDB::bind_method(D_METHOD("core_split_linux_classes", "freqs", "small_share"), &MenuCoreNative::core_split_linux_classes);
	ClassDB::bind_method(D_METHOD("core_split_mask", "classes", "many"), &MenuCoreNative::core_split_mask);
	ClassDB::bind_method(D_METHOD("core_split_watch_step", "w", "now", "ready", "tick", "ups_floor", "ups_low_sec", "ups_grace_sec", "ups_window_sec"),
			&MenuCoreNative::core_split_watch_step);

	// Paths & settings
	ClassDB::bind_method(D_METHOD("paths_read_data_dir", "exe"), &MenuCoreNative::paths_read_data_dir);
	ClassDB::bind_method(D_METHOD("paths_absolute", "path", "repo_dir"), &MenuCoreNative::paths_absolute);
	ClassDB::bind_method(D_METHOD("paths_parse_config_path_cfg", "text"), &MenuCoreNative::paths_parse_config_path_cfg);
	ClassDB::bind_method(D_METHOD("settings_worker_threads_cap", "cores", "raw_arg"), &MenuCoreNative::settings_worker_threads_cap);
	ClassDB::bind_method(D_METHOD("settings_recommended_preset", "cores", "adapter", "fps", "ups", "now"), &MenuCoreNative::settings_recommended_preset);
	ClassDB::bind_method(D_METHOD("settings_recommended_merged_materials", "adapter", "frame_ms", "gpu_ms"), &MenuCoreNative::settings_recommended_merged_materials);
	ClassDB::bind_method(D_METHOD("settings_models_cap", "value", "all_threshold"), &MenuCoreNative::settings_models_cap);
	ClassDB::bind_method(D_METHOD("settings_parse_resolution", "res"), &MenuCoreNative::settings_parse_resolution);
	ClassDB::bind_method(D_METHOD("settings_resolution_ratio", "res", "monitor"), &MenuCoreNative::settings_resolution_ratio);
	ClassDB::bind_method(D_METHOD("settings_render_scale_for", "render_scale", "ratio"), &MenuCoreNative::settings_render_scale_for);
	ClassDB::bind_method(D_METHOD("settings_resolution_choices", "monitor", "full_screen", "old_res", "default_size", "resolutions", "current"),
			&MenuCoreNative::settings_resolution_choices);
	ClassDB::bind_method(D_METHOD("settings_followed", "was", "size", "windowed", "default_size", "has_stash"), &MenuCoreNative::settings_followed);
	ClassDB::bind_method(D_METHOD("settings_render_size_note", "output", "drawn", "who"), &MenuCoreNative::settings_render_size_note);

	// Front-end / Settings window / Model packs window
	ClassDB::bind_method(D_METHOD("front_end_parse_address", "text"), &MenuCoreNative::front_end_parse_address);
	ClassDB::bind_method(D_METHOD("settings_wrap_tooltip", "text", "max_chars"), &MenuCoreNative::settings_wrap_tooltip);
	ClassDB::bind_method(D_METHOD("settings_format_numeric", "v", "step"), &MenuCoreNative::settings_format_numeric);
	ClassDB::bind_method(D_METHOD("settings_parse_slider_input", "raw", "from", "to", "step", "display_scale", "allow_all"),
			&MenuCoreNative::settings_parse_slider_input);
	ClassDB::bind_method(D_METHOD("settings_slug", "text"), &MenuCoreNative::settings_slug);
	ClassDB::bind_method(D_METHOD("packs_picker_variants", "fam", "names"), &MenuCoreNative::packs_picker_variants);
	ClassDB::bind_method(D_METHOD("packs_connection_shapes", "fam", "names"), &MenuCoreNative::packs_connection_shapes);
	ClassDB::bind_method(D_METHOD("packs_variant_label", "fam", "name"), &MenuCoreNative::packs_variant_label);
	ClassDB::bind_method(D_METHOD("packs_credit_line", "p"), &MenuCoreNative::packs_credit_line);
	ClassDB::bind_method(D_METHOD("packs_filter_items", "list", "filter"), &MenuCoreNative::packs_filter_items);
	ClassDB::bind_method(D_METHOD("packs_filter_keys", "keys", "filter", "icon_mode"), &MenuCoreNative::packs_filter_keys);
}
