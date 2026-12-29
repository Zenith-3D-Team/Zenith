// SPDX-License-Identifier: GPL-3.0-or-later
#include "ui_core_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/classes/marshalls.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/templates/hash_map.hpp>
#include <godot_cpp/templates/hash_set.hpp>
#include <godot_cpp/variant/char_string.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

static bool is_valid_utf8(const uint8_t *p_data, int64_t p_len) {
	int64_t i = 0;
	while (i < p_len) {
		uint8_t b0 = p_data[i];
		if (b0 <= 0x7F) {
			i += 1;
		} else if ((b0 & 0xE0) == 0xC0) {
			if (i + 1 >= p_len) return false;
			uint8_t b1 = p_data[i + 1];
			if ((b1 & 0xC0) != 0x80 || b0 < 0xC2) return false;
			i += 2;
		} else if ((b0 & 0xF0) == 0xE0) {
			if (i + 2 >= p_len) return false;
			uint8_t b1 = p_data[i + 1];
			uint8_t b2 = p_data[i + 2];
			if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) return false;
			if (b0 == 0xE0 && b1 < 0xA0) return false;
			if (b0 == 0xED && b1 >= 0xA0) return false; // UTF-16 surrogates
			i += 3;
		} else if ((b0 & 0xF8) == 0xF0) {
			if (i + 3 >= p_len) return false;
			uint8_t b1 = p_data[i + 1];
			uint8_t b2 = p_data[i + 2];
			uint8_t b3 = p_data[i + 3];
			if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return false;
			if (b0 == 0xF0 && b1 < 0x90) return false;
			if (b0 > 0xF4 || (b0 == 0xF4 && b1 >= 0x90)) return false;
			i += 4;
		} else {
			return false;
		}
	}
	return true;
}

static bool is_valid_base64_str(const String &p_s, String &r_clean) {
	int64_t n = p_s.length();
	if (n <= 0 || n > 32 * 1024 * 1024) {
		return false;
	}
	String cleaned;
	int64_t pad = 0;
	for (int64_t i = 0; i < n; ++i) {
		char32_t c = p_s[i];
		if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
			continue;
		}
		if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '/') {
			if (pad > 0) {
				return false;
			}
			cleaned += c;
		} else if (c == '=') {
			pad += 1;
			if (pad > 2) {
				return false;
			}
			cleaned += c;
		} else {
			return false;
		}
	}
	if (cleaned.is_empty() || (cleaned.length() % 4) != 0) {
		return false;
	}
	r_clean = cleaned;
	return true;
}

static String default_pretty(const String &p_name) {
	if (p_name.is_empty()) {
		return String();
	}
	String s = p_name.replace("-", " ");
	String head = s.substr(0, 1).to_upper();
	return head + s.substr(1);
}

static String call_pretty(const Callable &p_fn, const String &p_name) {
	if (p_fn.is_valid()) {
		return String(p_fn.call(p_name));
	}
	return default_pretty(p_name);
}

static String fmt_num_double(double p_v) {
	char buf[64];
	std::snprintf(buf, sizeof(buf), "%.2f", p_v);
	String s = String::utf8(buf);
	if (s.contains(".")) {
		s = s.rstrip("0").rstrip(".");
	}
	return s;
}

static bool is_equal_approx_gd(double p_a, double p_b) {
	if (p_a == p_b) {
		return true;
	}
	double tol = 1e-5 * std::abs(p_a);
	if (tol < 1e-5) {
		tol = 1e-5;
	}
	return std::abs(p_a - p_b) < tol;
}

static int64_t key_2i(int32_t p_x, int32_t p_y) {
	return ((int64_t)p_x << 32) | (int64_t)(uint32_t)p_y;
}

static bool is_ascii_alpha(char32_t p_c) {
	return p_c >= 'a' && p_c <= 'z';
}

static bool is_tag_char(char32_t p_c) {
	return (p_c >= 'a' && p_c <= 'z') || p_c == '-' || p_c == '.';
}

static bool is_icon_tag(const String &p_tag) {
	static const char *const k_tags[] = {
		"item", "fluid", "entity", "recipe", "technology", "virtual-signal", "tile",
		"planet", "space-location", "quality", "item-group", "achievement",
		"space-platform", "armor", "special-item", "shortcut", "tip", "space-age", "img"
	};
	for (const char *known : k_tags) {
		if (p_tag == known) {
			return true;
		}
	}
	return false;
}

static bool is_military_type(const String &p_type) {
	static const char *const k_types[] = {
		"wall", "gate", "ammo-turret", "electric-turret", "fluid-turret",
		"artillery-turret", "turret", "car", "spider-vehicle", "character"
	};
	for (int i = 0; i < 10; ++i) {
		if (p_type == k_types[i]) {
			return true;
		}
	}
	return false;
}

static bool is_effect_count(const String &p_t) {
	static const char *const k_counts[] = {
		"bulk-inserter-capacity-bonus", "inserter-stack-size-bonus", "worker-robot-storage",
		"maximum-following-robots-count", "character-logistic-trash-slots",
		"character-inventory-slots-bonus", "character-health-bonus", "character-build-distance",
		"character-reach-distance", "character-resource-reach-distance", "character-item-pickup-distance",
		"character-item-drop-distance", "character-loot-pickup-distance",
		"max-failed-attempts-per-tick-per-construction-queue",
		"max-successful-attempts-per-tick-per-construction-queue",
		"deconstruction-time-to-live", "beacon-distribution", "max-cargo-bay-unloading-distance"
	};
	for (int i = 0; i < 18; ++i) {
		if (p_t == k_counts[i]) {
			return true;
		}
	}
	return false;
}

static String bp_kind_of(const Dictionary &p_rec) {
	static const char *const k_kinds[] = {
		"blueprint", "blueprint_book", "deconstruction_planner", "upgrade_planner"
	};
	for (int i = 0; i < 4; ++i) {
		String k = String::utf8(k_kinds[i]);
		if (p_rec.has(k) && p_rec[k].get_type() == Variant::DICTIONARY) {
			return k;
		}
	}
	return String();
}

static String bp_item_from_kind(const String &p_k) {
	if (p_k == "blueprint") return "blueprint";
	if (p_k == "blueprint_book") return "blueprint-book";
	if (p_k == "deconstruction_planner") return "deconstruction-planner";
	if (p_k == "upgrade_planner") return "upgrade-planner";
	return String();
}

static Array dict_list(const Variant &p_v) {
	Array out;
	if (p_v.get_type() != Variant::ARRAY) {
		return out;
	}
	Array src = p_v;
	for (int64_t i = 0; i < src.size(); ++i) {
		if (src[i].get_type() == Variant::DICTIONARY) {
			out.append(src[i]);
		}
	}
	return out;
}

static int64_t tech_order_less(const Dictionary &p_techs, const String &p_a, const String &p_b) {
	Dictionary da = p_techs.get(p_a, Dictionary());
	Dictionary db = p_techs.get(p_b, Dictionary());
	String oa = String(da.get("order", ""));
	String ob = String(db.get("order", ""));
	if (oa != ob) {
		return oa < ob ? -1 : 1;
	}
	if (p_a != p_b) {
		return p_a < p_b ? -1 : 1;
	}
	return 0;
}

static void add_missing_dfs(const Dictionary &p_techs, const String &p_tech,
		std::unordered_set<std::string> &p_have, std::unordered_set<std::string> &p_visiting,
		PackedStringArray &p_out) {
	std::string tkey = p_tech.utf8().get_data();
	if (p_visiting.count(tkey)) {
		return;
	}
	p_visiting.insert(tkey);
	Variant iv = p_techs.get(p_tech, Variant());
	if (iv.get_type() == Variant::DICTIONARY) {
		Dictionary info = iv;
		Variant pv = info.get("prerequisites", Array());
		if (pv.get_type() == Variant::ARRAY) {
			Array raw_pres = pv;
			std::vector<String> pres;
			pres.reserve(raw_pres.size());
			for (int64_t i = 0; i < raw_pres.size(); ++i) {
				String ps = String(raw_pres[i]);
				if (p_techs.has(ps)) {
					pres.push_back(ps);
				}
			}
			std::sort(pres.begin(), pres.end(), [&](const String &a, const String &b) {
				return tech_order_less(p_techs, a, b) < 0;
			});
			for (const String &p : pres) {
				std::string pkey = p.utf8().get_data();
				if (p_have.count(pkey)) {
					continue;
				}
				Dictionary pd = p_techs[p];
				if ((int)pd.get("state", 0) == 2) {
					continue;
				}
				p_have.insert(pkey);
				add_missing_dfs(p_techs, p, p_have, p_visiting, p_out);
				p_out.append(p);
			}
		}
	}
	p_visiting.erase(tkey);
}

static bool chain_blocked_dfs(const Dictionary &p_techs, const String &p_tech,
		std::unordered_map<std::string, int> &p_memo) {
	std::string tkey = p_tech.utf8().get_data();
	auto it = p_memo.find(tkey);
	if (it != p_memo.end()) {
		return it->second == 1;
	}
	p_memo[tkey] = 0; // cycle guard
	bool out = false;
	Variant iv = p_techs.get(p_tech, Variant());
	if (iv.get_type() == Variant::DICTIONARY) {
		Dictionary info = iv;
		Variant pv = info.get("prerequisites", Array());
		if (pv.get_type() == Variant::ARRAY) {
			Array pres = pv;
			for (int64_t i = 0; i < pres.size(); ++i) {
				String pn = String(pres[i]);
				Variant pre_v = p_techs.get(pn, Variant());
				if (pre_v.get_type() != Variant::DICTIONARY) {
					continue;
				}
				Dictionary pre = pre_v;
				if (pre.is_empty() || (int)pre.get("state", 0) == 2) {
					continue;
				}
				if (!String(pre.get("trigger", "")).is_empty() || chain_blocked_dfs(p_techs, pn, p_memo)) {
					out = true;
					break;
				}
			}
		}
	}
	p_memo[tkey] = out ? 1 : 0;
	return out;
}

static String slot_item_key(const Dictionary &p_s, const StringName &p_k_item, const StringName &p_k_quality) {
	String q = String(p_s.get(p_k_quality, ""));
	if (q.is_empty()) {
		q = "normal";
	}
	return String(p_s.get(p_k_item, "")) + "\t" + q;
}

static int refill_slot_impl(const Array &p_slots, const String &p_item, const String &p_quality,
		const StringName &p_k_item, const StringName &p_k_count, const StringName &p_k_quality) {
	int other = 0;
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_slots[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary s = p_slots[i];
		if (String(s.get(p_k_item, "")) != p_item || (int64_t)s.get(p_k_count, 0) <= 0) {
			continue;
		}
		if (String(s.get(p_k_quality, "normal")) == p_quality) {
			return (int)i + 1;
		}
		if (other == 0) {
			other = (int)i + 1;
		}
	}
	return other;
}

static String built_quality_impl(const Array &p_slots, const String &p_item, const String &p_wanted,
		const StringName &p_k_item, const StringName &p_k_count, const StringName &p_k_quality) {
	std::vector<String> have;
	bool has_wanted = false;
	bool has_normal = false;
	for (int64_t i = 0; i < p_slots.size(); ++i) {
		if (p_slots[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary s = p_slots[i];
		if (String(s.get(p_k_item, "")) == p_item && (int64_t)s.get(p_k_count, 0) > 0) {
			String q = String(s.get(p_k_quality, "normal"));
			if (q == p_wanted) has_wanted = true;
			if (q == "normal") has_normal = true;
			have.push_back(q);
		}
	}
	if (has_wanted || have.empty()) {
		return p_wanted;
	}
	if (has_normal) {
		return "normal";
	}
	std::sort(have.begin(), have.end());
	return have[0];
}

struct RawMaker {
	Dictionary recipe;
	String name;
	double energy = 0.0;
	double made = 1.0;
	Array ingredients;
};

static void build_makers_map(const Array &p_recipes, std::unordered_map<std::string, RawMaker> &r_makers,
		std::unordered_map<std::string, Dictionary> &r_by_name,
		const StringName &p_k_name, const StringName &p_k_hand, const StringName &p_k_products,
		const StringName &p_k_ingredients, const StringName &p_k_energy) {
	for (int64_t i = 0; i < p_recipes.size(); ++i) {
		if (p_recipes[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary r = p_recipes[i];
		String rname = String(r.get(p_k_name, ""));
		if (!rname.is_empty()) {
			r_by_name[rname.utf8().get_data()] = r;
		}
		if (!bool(r.get(p_k_hand, true))) {
			continue;
		}
		Variant pv = r.get(p_k_products, Array());
		Variant iv = r.get(p_k_ingredients, Array());
		if (pv.get_type() != Variant::ARRAY || iv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array products = pv;
		Array ingredients = iv;
		if (products.size() == 1 && products[0].get_type() == Variant::ARRAY && !ingredients.is_empty()) {
			Array p0 = products[0];
			if (p0.size() >= 2 && (double)p0[1] > 0.0) {
				String made = String(p0[0]);
				std::string mkey = made.utf8().get_data();
				if (r_makers.find(mkey) == r_makers.end() || rname == made) {
					RawMaker mk;
					mk.recipe = r;
					mk.name = rname;
					mk.energy = std::max(0.0, (double)r.get(p_k_energy, 0.0));
					mk.made = (double)p0[1];
					mk.ingredients = ingredients;
					r_makers[mkey] = mk;
				}
			}
		}
	}
}

static void add_raw_rec(const Dictionary &p_r, double p_crafts,
		const std::unordered_map<std::string, RawMaker> &p_makers,
		double &r_time, Dictionary &r_items, bool &r_expanded, bool &r_too_complex,
		std::vector<std::string> &p_path, int p_max_depth,
		const StringName &p_k_energy, const StringName &p_k_ingredients) {
	double energy = std::max(0.0, (double)p_r.get(p_k_energy, 0.0));
	r_time += energy * p_crafts;
	Variant iv = p_r.get(p_k_ingredients, Array());
	if (iv.get_type() != Variant::ARRAY) {
		return;
	}
	Array ings = iv;
	for (int64_t i = 0; i < ings.size(); ++i) {
		if (ings[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array ing = ings[i];
		if (ing.size() < 2) {
			continue;
		}
		String item = String(ing[0]);
		double amount = (double)ing[1] * p_crafts;
		auto it = p_makers.find(item.utf8().get_data());
		if (it == p_makers.end()) {
			r_items[item] = (double)r_items.get(item, 0.0) + amount;
		} else {
			std::string mname = it->second.name.utf8().get_data();
			bool in_path = std::find(p_path.begin(), p_path.end(), mname) != p_path.end();
			if (in_path || (int)p_path.size() >= p_max_depth) {
				r_too_complex = true;
			} else {
				r_expanded = true;
				p_path.push_back(mname);
				double made = std::max(1e-6, it->second.made);
				add_raw_rec(it->second.recipe, amount / made, p_makers, r_time, r_items,
						r_expanded, r_too_complex, p_path, p_max_depth, p_k_energy, p_k_ingredients);
				p_path.pop_back();
			}
		}
	}
}

static bool supply_rec(const String &p_item, double p_amount,
		std::unordered_map<std::string, double> &p_pool,
		const std::unordered_map<std::string, RawMaker> &p_makers,
		std::vector<std::string> &p_path, int p_max_depth) {
	std::string ikey = p_item.utf8().get_data();
	double have = 0.0;
	auto pit = p_pool.find(ikey);
	if (pit != p_pool.end()) {
		have = pit->second;
	}
	if (have >= p_amount) {
		p_pool[ikey] = have - p_amount;
		return true;
	}
	auto mit = p_makers.find(ikey);
	if (mit == p_makers.end()) {
		return false;
	}
	const RawMaker &mk = mit->second;
	std::string mkey = mk.name.utf8().get_data();
	if (std::find(p_path.begin(), p_path.end(), mkey) != p_path.end() || (int)p_path.size() >= p_max_depth) {
		return false;
	}
	double made = std::max(1e-6, mk.made);
	double crafts = std::ceil((p_amount - have) / made);
	std::unordered_map<std::string, double> trial = p_pool;
	trial[ikey] = 0.0;
	p_path.push_back(mkey);
	bool ok = true;
	for (int64_t i = 0; i < mk.ingredients.size(); ++i) {
		if (mk.ingredients[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array ing = mk.ingredients[i];
		if (ing.size() >= 2) {
			if (!supply_rec(String(ing[0]), (double)ing[1] * crafts, trial, p_makers, p_path, p_max_depth)) {
				ok = false;
				break;
			}
		}
	}
	p_path.pop_back();
	if (!ok) {
		return false;
	}
	trial[ikey] = crafts * made - (p_amount - have);
	p_pool.swap(trial);
	return true;
}

static double seg_dist_2d(double px, double py, double ax, double ay, double bx, double by) {
	double abx = bx - ax;
	double aby = by - ay;
	double denom = abx * abx + aby * aby;
	if (denom < 1e-5) {
		double dx = px - ax;
		double dy = py - ay;
		return std::sqrt(dx * dx + dy * dy);
	}
	double t = ((px - ax) * abx + (py - ay) * aby) / denom;
	t = std::clamp(t, 0.0, 1.0);
	double dx = px - (ax + abx * t);
	double dy = py - (ay + aby * t);
	return std::sqrt(dx * dx + dy * dy);
}

// --- Lua table scanner for ui_sounds.gd ---

static std::string lua_without_comments(const std::string &p_text) {
	if (p_text.find("--") == std::string::npos) {
		return p_text;
	}
	std::string out;
	out.reserve(p_text.size());
	size_t i = 0;
	size_t n = p_text.size();
	while (i < n) {
		size_t eol = p_text.find('\n', i);
		if (eol == std::string::npos) {
			eol = n;
		}
		size_t dash = p_text.find("--", i);
		if (dash != std::string::npos && dash < eol) {
			int quotes = 0;
			for (size_t k = i; k < dash; ++k) {
				if (p_text[k] == '"') {
					quotes++;
				}
			}
			if ((quotes % 2) == 0) {
				out.append(p_text, i, dash - i);
			} else {
				out.append(p_text, i, eol - i);
			}
		} else {
			out.append(p_text, i, eol - i);
		}
		if (eol < n) {
			out.push_back('\n');
			i = eol + 1;
		} else {
			break;
		}
	}
	return out;
}

static bool is_ident_start(char c) {
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

static bool is_ident_char(char c) {
	return is_ident_start(c) || (c >= '0' && c <= '9');
}

static std::string lua_key_before(const std::string &p_text, size_t p_pos) {
	size_t from = p_pos > 60 ? p_pos - 60 : 0;
	size_t k = p_pos;
	while (k > from && (p_text[k - 1] == ' ' || p_text[k - 1] == '\t' || p_text[k - 1] == '\r' || p_text[k - 1] == '\n')) {
		--k;
	}
	if (k == from || p_text[k - 1] != '=') {
		return std::string();
	}
	--k;
	while (k > from && (p_text[k - 1] == ' ' || p_text[k - 1] == '\t' || p_text[k - 1] == '\r' || p_text[k - 1] == '\n')) {
		--k;
	}
	size_t end = k;
	while (k > from && is_ident_char(p_text[k - 1])) {
		--k;
	}
	if (k < end && is_ident_start(p_text[k])) {
		return p_text.substr(k, end - k);
	}
	return std::string();
}

static std::string lua_str_value(const std::string &p_own, const char *p_key) {
	size_t klen = std::strlen(p_key);
	size_t i = 0;
	size_t n = p_own.size();
	while (i + klen < n) {
		size_t found = p_own.find(p_key, i);
		if (found == std::string::npos) {
			return std::string();
		}
		bool prev_ok = (found == 0) || !((p_own[found - 1] >= 'a' && p_own[found - 1] <= 'z') || p_own[found - 1] == '_');
		size_t p = found + klen;
		while (p < n && (p_own[p] == ' ' || p_own[p] == '\t' || p_own[p] == '\r' || p_own[p] == '\n')) {
			++p;
		}
		if (prev_ok && p < n && p_own[p] == '=') {
			++p;
			while (p < n && (p_own[p] == ' ' || p_own[p] == '\t' || p_own[p] == '\r' || p_own[p] == '\n')) {
				++p;
			}
			if (p < n && p_own[p] == '"') {
				++p;
				size_t q = p_own.find('"', p);
				if (q != std::string::npos) {
					return p_own.substr(p, q - p);
				}
			}
		}
		i = found + 1;
	}
	return std::string();
}

static bool lua_extract_file(const std::string &p_text, std::string &r_mod_path) {
	size_t i = 0;
	size_t n = p_text.size();
	while (i < n) {
		size_t q1 = p_text.find("\"__", i);
		if (q1 == std::string::npos) {
			return false;
		}
		size_t m_start = q1 + 3;
		size_t m_end = m_start;
		while (m_end < n && ((p_text[m_end] >= 'a' && p_text[m_end] <= 'z') ||
				(p_text[m_end] >= '0' && p_text[m_end] <= '9') || p_text[m_end] == '-')) {
			++m_end;
		}
		if (m_end > m_start && m_end + 2 < n && p_text[m_end] == '_' && p_text[m_end + 1] == '_' && p_text[m_end + 2] == '/') {
			size_t p_start = m_end + 3;
			size_t q2 = p_text.find('"', p_start);
			if (q2 != std::string::npos && q2 > p_start + 4) {
				std::string sub = p_text.substr(p_start, q2 - p_start);
				if ((sub.size() >= 4 && sub.compare(sub.size() - 4, 4, ".ogg") == 0) ||
						(sub.size() >= 4 && sub.compare(sub.size() - 4, 4, ".wav") == 0)) {
					r_mod_path = p_text.substr(m_start, m_end - m_start) + "/" + sub;
					return true;
				}
			}
		}
		i = q1 + 1;
	}
	return false;
}

static double lua_extract_vol(const std::string &p_text) {
	size_t i = 0;
	size_t n = p_text.size();
	while (i < n) {
		size_t f = p_text.find("volume", i);
		if (f == std::string::npos) {
			return 1.0;
		}
		size_t p = f + 6;
		while (p < n && (p_text[p] == ' ' || p_text[p] == '\t' || p_text[p] == '\r' || p_text[p] == '\n')) {
			++p;
		}
		if (p < n && p_text[p] == '=') {
			++p;
			while (p < n && (p_text[p] == ' ' || p_text[p] == '\t' || p_text[p] == '\r' || p_text[p] == '\n')) {
				++p;
			}
			size_t num_start = p;
			while (p < n && ((p_text[p] >= '0' && p_text[p] <= '9') || p_text[p] == '.')) {
				++p;
			}
			if (p > num_start) {
				return String::utf8(p_text.substr(num_start, p - num_start).c_str()).to_float();
			}
		}
		i = f + 1;
	}
	return 1.0;
}

struct LuaBraces {
	std::string text;
	std::vector<size_t> pos;
	std::vector<int> match_of;
	std::vector<int> parent_of;

	explicit LuaBraces(const std::string &p_src) : text(p_src) {
		std::vector<int> stack;
		for (size_t i = 0; i < text.size(); ++i) {
			if (text[i] == '{' || text[i] == '}') {
				int idx = (int)pos.size();
				pos.push_back(i);
				match_of.push_back(-1);
				parent_of.push_back(-1);
				if (text[i] == '{') {
					parent_of[idx] = stack.empty() ? -1 : stack.back();
					stack.push_back(idx);
				} else if (!stack.empty()) {
					int o = stack.back();
					stack.pop_back();
					match_of[o] = idx;
					match_of[idx] = o;
				}
			}
		}
	}

	int enclosing(size_t p) const {
		auto it = std::lower_bound(pos.begin(), pos.end(), p);
		int i = (int)(it - pos.begin()) - 1;
		if (i < 0) {
			return -1;
		}
		if (text[pos[i]] == '{') {
			return i;
		}
		int o = match_of[i];
		return o >= 0 ? parent_of[o] : -1;
	}

	std::string body(int p_open) const {
		if (p_open < 0 || p_open >= (int)match_of.size()) {
			return std::string();
		}
		int close = match_of[p_open];
		if (close < 0) {
			return std::string();
		}
		return text.substr(pos[p_open] + 1, pos[close] - pos[p_open] - 1);
	}

	std::string top_level(int p_open) const {
		if (p_open < 0 || p_open >= (int)match_of.size()) {
			return std::string();
		}
		int close = match_of[p_open];
		if (close < 0) {
			return std::string();
		}
		std::string out;
		size_t at = pos[p_open] + 1;
		int depth = 0;
		for (int i = p_open + 1; i < close; ++i) {
			bool is_open = (text[pos[i]] == '{');
			if (depth == 0 && is_open) {
				out.append(text, at, pos[i] - at);
				out.append("{}");
			}
			if (is_open) {
				depth += 1;
			} else {
				depth -= 1;
				if (depth == 0) {
					at = pos[i] + 1;
				}
			}
		}
		if (depth == 0 && pos[close] >= at) {
			out.append(text, at, pos[close] - at);
		}
		return out;
	}

	std::vector<std::pair<int, std::string>> children(int p_open) const {
		std::vector<std::pair<int, std::string>> out;
		if (p_open < 0 || p_open >= (int)match_of.size()) {
			return out;
		}
		int close = match_of[p_open];
		if (close < 0) {
			return out;
		}
		int i = p_open + 1;
		while (i < close && i >= 0) {
			if (text[pos[i]] == '{') {
				out.emplace_back(i, lua_key_before(text, pos[i]));
				i = (match_of[i] > i) ? (match_of[i] + 1) : close;
			} else {
				i += 1;
			}
		}
		return out;
	}
};

static bool lua_sound_value(const LuaBraces &p_lt, const std::string &p_own,
		const std::vector<std::pair<int, std::string>> &p_subs, const char *p_key,
		Dictionary &r_out, const StringName &p_k_path, const StringName &p_k_volume) {
	std::string s = lua_str_value(p_own, p_key);
	if (!s.empty()) {
		std::string quoted = "\"" + s + "\"";
		std::string mod_path;
		if (lua_extract_file(quoted, mod_path)) {
			set_dict(r_out, Dictionary());
			r_out[p_k_path] = String::utf8(mod_path.c_str());
			r_out[p_k_volume] = 1.0;
		} else {
			set_dict(r_out, Dictionary());
		}
		return true;
	}
	for (const auto &c : p_subs) {
		if (c.second == p_key) {
			std::string body = p_lt.body(c.first);
			std::string mod_path;
			if (!lua_extract_file(body, mod_path)) {
				set_dict(r_out, Dictionary());
			} else {
				set_dict(r_out, Dictionary());
				r_out[p_k_path] = String::utf8(mod_path.c_str());
				r_out[p_k_volume] = lua_extract_vol(body);
			}
			return true;
		}
	}
	return false;
}

static bool lua_nested_sound(const LuaBraces &p_lt, const std::vector<std::pair<int, std::string>> &p_subs,
		const char *p_key, Dictionary &r_out, const StringName &p_k_path, const StringName &p_k_volume) {
	for (const auto &c : p_subs) {
		const std::string &k = c.second;
		if (k.size() < 6 || k.compare(k.size() - 6, 6, "button") != 0) {
			continue;
		}
		std::string own = p_lt.top_level(c.first);
		if (own.find("_style\"") == std::string::npos) {
			continue;
		}
		if (lua_sound_value(p_lt, own, p_lt.children(c.first), p_key, r_out, p_k_path, p_k_volume)) {
			return true;
		}
	}
	return false;
}

} // namespace

UiCoreNative::UiCoreNative() :
		k_item("item"),
		k_count("count"),
		k_quality("quality"),
		k_freshness("freshness"),
		k_durability("durability"),
		k_name("name"),
		k_group("group"),
		k_subgroup("subgroup"),
		k_order("order"),
		k_group_index("group_index"),
		k_energy("energy"),
		k_categories("categories"),
		k_hand("hand"),
		k_ingredients("ingredients"),
		k_products("products"),
		k_server_craftable("server_craftable"),
		k_craftable("craftable"),
		k_recipe("recipe"),
		k_progress("progress"),
		k_predicted("predicted"),
		k_prerequisites("prerequisites"),
		k_seconds("seconds"),
		k_state("state"),
		k_trigger("trigger"),
		k_effects("effects"),
		k_level("level"),
		k_max_level("max_level"),
		k_trigger_detail("trigger_detail"),
		k_saved("saved"),
		k_formula("formula"),
		k_essential("essential"),
		k_effects_more("effects_more"),
		k_t("t"),
		k_s("s"),
		k_color("color"),
		k_font("font"),
		k_tip("tip"),
		k_kind("kind"),
		k_at("at"),
		k_surface("surface"),
		k_id("id"),
		k_si("si"),
		k_u("u"),
		k_p("p"),
		k_m("m"),
		k_h("h"),
		k_lbl("lbl"),
		k_av("av"),
		k_pd("pd"),
		k_i("i"),
		k_type("type"),
		k_parent("parent"),
		k_click("click"),
		k_opened("opened"),
		k_path("path"),
		k_volume("volume"),
		k_found("found"),
		k_text("text"),
		k_icon_name("icon_name"),
		k_position("position"),
		k_label("label"),
		k_n("n"),
		k_boxes("boxes"),
		k_edges("edges"),
		k_cells("cells"),
		k_tag("tag"),
		k_x("x"),
		k_y("y"),
		k_w("w"),
		k_src("src"),
		k_ix("ix"),
		k_ic("ic"),
		k_min("min"),
		k_max("max"),
		k_index("index"),
		k_connected("connected"),
		k_unit("unit") {
}

// ============================================================================
// bp_string.gd
// ============================================================================

Dictionary UiCoreNative::bp_decode(const String &p_text) const {
	String s = p_text.strip_edges();
	if (s.length() < 2 || s[0] != '0') {
		return Dictionary();
	}
	String clean_b64;
	if (!is_valid_base64_str(s.substr(1), clean_b64)) {
		return Dictionary();
	}
	Marshalls *marshalls = Marshalls::get_singleton();
	if (marshalls == nullptr) {
		return Dictionary();
	}
	PackedByteArray raw = marshalls->base64_to_raw(clean_b64);
	if (raw.size() < 6) {
		return Dictionary();
	}
	// Check zlib header (CMF/FLG: deflate method 8, FCHECK % 31 == 0)
	uint8_t cmf = raw[0];
	uint8_t flg = raw[1];
	if ((cmf & 0x0F) != 8 || (((uint16_t)cmf << 8) | flg) % 31 != 0) {
		return Dictionary();
	}
	constexpr int64_t MAX_JSON_BYTES = 64 * 1024 * 1024;
	PackedByteArray json_bytes = raw.decompress_dynamic(MAX_JSON_BYTES, FileAccess::COMPRESSION_DEFLATE);
	if (json_bytes.is_empty() || json_bytes.size() > MAX_JSON_BYTES) {
		return Dictionary();
	}
	if (!is_valid_utf8(json_bytes.ptr(), json_bytes.size())) {
		return Dictionary();
	}
	Variant d = JSON::parse_string(json_bytes.get_string_from_utf8());
	if (d.get_type() != Variant::DICTIONARY) {
		return Dictionary();
	}
	Dictionary dict = d;
	if (bp_kind_of(dict).is_empty()) {
		return Dictionary();
	}
	return dict;
}

Variant UiCoreNative::bp_plain(const Variant &p_v) const {
	Variant::Type t = p_v.get_type();
	if (t == Variant::FLOAT) {
		double f = (double)p_v;
		if (std::isfinite(f) && std::abs(f) < 9.0e15 && f == std::floor(f)) {
			return (int64_t)f;
		}
		return p_v;
	}
	if (t == Variant::DICTIONARY) {
		Dictionary d = p_v;
		Dictionary out;
		Array keys = d.keys();
		for (int64_t i = 0; i < keys.size(); ++i) {
			Variant k = keys[i];
			out[k] = bp_plain(d[k]);
		}
		return out;
	}
	if (t == Variant::ARRAY) {
		Array a = p_v;
		Array out;
		out.resize(a.size());
		for (int64_t i = 0; i < a.size(); ++i) {
			out[i] = bp_plain(a[i]);
		}
		return out;
	}
	return p_v;
}

String UiCoreNative::bp_encode(const Dictionary &p_record) const {
	Marshalls *marshalls = Marshalls::get_singleton();
	if (marshalls == nullptr) {
		return String();
	}
	String json = JSON::stringify(bp_plain(p_record));
	PackedByteArray buf = json.to_utf8_buffer();
	PackedByteArray comp = buf.compress(FileAccess::COMPRESSION_DEFLATE);
	return String("0") + marshalls->raw_to_base64(comp);
}

String UiCoreNative::bp_kind(const Dictionary &p_record) const {
	return bp_kind_of(p_record);
}

String UiCoreNative::bp_item_of(const Dictionary &p_record) const {
	return bp_item_from_kind(bp_kind_of(p_record));
}

Dictionary UiCoreNative::bp_body(const Dictionary &p_record) const {
	String k = bp_kind_of(p_record);
	return k.is_empty() ? Dictionary() : Dictionary(p_record[k]);
}

Array UiCoreNative::bp_icons(const Dictionary &p_record) const {
	Dictionary b = bp_body(p_record);
	Variant list;
	if (b.has("icons")) {
		list = b["icons"];
	} else if (b.get("settings", Variant()).get_type() == Variant::DICTIONARY) {
		Dictionary st = b["settings"];
		list = st.get("icons", Array());
	}
	Array out;
	if (list.get_type() == Variant::ARRAY) {
		Array src = list;
		std::vector<Variant> sorted; // (a sort moves them: dict_set.h)
		sorted.reserve(src.size());
		for (int64_t i = 0; i < src.size(); ++i) {
			if (src[i].get_type() == Variant::DICTIONARY) {
				sorted.push_back(src[i]);
			}
		}
		std::stable_sort(sorted.begin(), sorted.end(), [](const Variant &p_a, const Variant &p_c) {
			const Dictionary a = p_a;
			const Dictionary c = p_c;
			return (int64_t)a.get("index", 0) < (int64_t)c.get("index", 0);
		});
		for (const Variant &v : sorted) {
			const Dictionary d = v;
			if (d.get("signal", Variant()).get_type() == Variant::DICTIONARY) {
				Dictionary sig = d["signal"];
				Array entry;
				entry.append(String(sig.get(k_type, "item")));
				entry.append(String(sig.get(k_name, "")));
				out.append(entry);
			}
		}
	}
	return out;
}

void UiCoreNative::bp_set_icons(Dictionary p_record, const Array &p_list) const {
	Dictionary b = bp_body(p_record);
	Array out;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array icon = p_list[i];
		if (icon.size() < 2 || String(icon[1]).is_empty()) {
			continue;
		}
		Dictionary sig;
		sig[k_name] = String(icon[1]);
		if (String(icon[0]) != "item") {
			sig[k_type] = String(icon[0]);
		}
		Dictionary item;
		item["signal"] = sig;
		item[k_index] = (int64_t)(i + 1);
		out.append(item);
	}
	Dictionary holder = b;
	String k = bp_kind_of(p_record);
	if (k == "deconstruction_planner" || k == "upgrade_planner") {
		if (b.get("settings", Variant()).get_type() != Variant::DICTIONARY) {
			b["settings"] = Dictionary();
		}
		set_dict(holder, b["settings"]);
	}
	if (out.is_empty()) {
		holder.erase("icons");
	} else {
		holder["icons"] = out;
	}
}

Array UiCoreNative::bp_components(const Dictionary &p_record) const {
	Dictionary b = bp_body(p_record);
	struct Entry {
		String name;
		String what;
		int64_t count = 0;
	};
	std::unordered_map<std::string, Entry> counts;
	auto add_list = [&](const Array &arr, const String &what, const char *prefix) {
		for (int64_t i = 0; i < arr.size(); ++i) {
			Dictionary d = arr[i];
			String nm = String(d.get(k_name, ""));
			std::string key = std::string(prefix) + nm.utf8().get_data();
			auto &e = counts[key];
			if (e.count == 0) {
				e.name = nm;
				e.what = what;
			}
			e.count += 1;
		}
	};
	add_list(dict_list(b.get("entities", Array())), "entity", "e:");
	add_list(dict_list(b.get("tiles", Array())), "tile", "t:");
	std::vector<Entry> sorted;
	sorted.reserve(counts.size());
	for (const auto &kv : counts) {
		sorted.push_back(kv.second);
	}
	std::sort(sorted.begin(), sorted.end(), [](const Entry &a, const Entry &c) {
		if (a.count != c.count) {
			return a.count > c.count;
		}
		return a.name < c.name;
	});
	Array out;
	for (const Entry &e : sorted) {
		Array row;
		row.append(e.name);
		row.append(e.count);
		row.append(e.what);
		out.append(row);
	}
	return out;
}

void UiCoreNative::bp_remove_component(Dictionary p_record, const String &p_name, const String &p_what) const {
	Dictionary b = bp_body(p_record);
	if (p_what == "tile") {
		Array tiles = dict_list(b.get("tiles", Array()));
		Array kept;
		for (int64_t i = 0; i < tiles.size(); ++i) {
			Dictionary t = tiles[i];
			if (String(t.get(k_name, "")) != p_name) {
				kept.append(t);
			}
		}
		if (kept.is_empty()) {
			b.erase("tiles");
		} else {
			b["tiles"] = kept;
		}
		return;
	}
	std::unordered_set<int64_t> gone;
	Array kept;
	Array ents = dict_list(b.get("entities", Array()));
	for (int64_t i = 0; i < ents.size(); ++i) {
		Dictionary e = ents[i];
		if (String(e.get(k_name, "")) == p_name) {
			gone.insert((int64_t)e.get("entity_number", 0));
		} else {
			kept.append(e);
		}
	}
	if (kept.is_empty()) {
		b.erase("entities");
	} else {
		b["entities"] = kept;
	}
	if (b.get("wires", Variant()).get_type() == Variant::ARRAY) {
		Array wires = b["wires"];
		Array kept_w;
		for (int64_t i = 0; i < wires.size(); ++i) {
			if (wires[i].get_type() == Variant::ARRAY) {
				Array w = wires[i];
				if (w.size() >= 4 && !gone.count((int64_t)w[0]) && !gone.count((int64_t)w[2])) {
					kept_w.append(w);
				}
			}
		}
		b["wires"] = kept_w;
	}
	if (b.get("schedules", Variant()).get_type() == Variant::ARRAY) {
		Array scheds = b["schedules"];
		for (int64_t i = 0; i < scheds.size(); ++i) {
			if (scheds[i].get_type() == Variant::DICTIONARY) {
				Dictionary sched = scheds[i];
				if (sched.get("locomotives", Variant()).get_type() == Variant::ARRAY) {
					Array locs = sched["locomotives"];
					Array kept_l;
					for (int64_t j = 0; j < locs.size(); ++j) {
						if (!gone.count((int64_t)locs[j])) {
							kept_l.append(locs[j]);
						}
					}
					sched["locomotives"] = kept_l;
				}
			}
		}
	}
}

Array UiCoreNative::bp_pages(const Dictionary &p_record) const {
	static const char *const k_items[] = {
		"blueprint", "blueprint_book", "deconstruction_planner", "upgrade_planner"
	};
	Array bps = dict_list(bp_body(p_record).get("blueprints", Array()));
	std::vector<std::pair<int64_t, Variant>> rows; // (a sort moves them: dict_set.h)
	for (int64_t i = 0; i < bps.size(); ++i) {
		Dictionary p = bps[i];
		Dictionary inner;
		for (int k = 0; k < 4; ++k) {
			String key = String::utf8(k_items[k]);
			if (p.has(key)) {
				inner[key] = p[key];
			}
		}
		if (!inner.is_empty()) {
			int64_t idx = (int64_t)p.get(k_index, (int64_t)rows.size());
			rows.emplace_back(idx, inner);
		}
	}
	std::stable_sort(rows.begin(), rows.end(), [](const auto &a, const auto &c) {
		return a.first < c.first;
	});
	Array out;
	for (const auto &r : rows) {
		Array pair;
		pair.append(r.first);
		pair.append(r.second);
		out.append(pair);
	}
	return out;
}

void UiCoreNative::bp_set_pages(Dictionary p_record, const Array &p_list) const {
	Dictionary b = bp_body(p_record);
	Array out;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() == Variant::DICTIONARY) {
			Dictionary page = Dictionary(p_list[i]).duplicate();
			page[k_index] = i;
			out.append(page);
		}
	}
	if (out.is_empty()) {
		b.erase("blueprints");
	} else {
		b["blueprints"] = out;
	}
	int64_t active = (int64_t)b.get("active_index", 0);
	int64_t hi = std::max<int64_t>(out.size() - 1, 0);
	b["active_index"] = std::clamp<int64_t>(active, 0, hi);
}

// One of an upgrade planner's rules. from_quality "" takes any quality; to_quality "" keeps the entity's.
struct BpUpgradeRule {
	String from, from_quality, comparator, to, to_quality;
};

// Factorio's quality levels (quality.lua), unless the game sent its own.
static int bp_quality_level(const Dictionary &p_levels, const String &p_name) {
	if (p_levels.has(p_name)) {
		return (int)(int64_t)p_levels[p_name];
	}
	if (p_name == "uncommon") return 1;
	if (p_name == "rare") return 2;
	if (p_name == "epic") return 3;
	if (p_name == "legendary") return 5;
	return 0;
}

static bool bp_quality_matches(const BpUpgradeRule &p_rule, const String &p_quality, const Dictionary &p_levels) {
	if (p_rule.from_quality.is_empty()) {
		return true;
	}
	const String &c = p_rule.comparator;
	if (c.is_empty() || c == "=") {
		return p_quality == p_rule.from_quality;
	}
	if (c == String::utf8("\u2260") || c == "!=") {
		return p_quality != p_rule.from_quality;
	}
	const int have = bp_quality_level(p_levels, p_quality);
	const int want = bp_quality_level(p_levels, p_rule.from_quality);
	if (c == ">") return have > want;
	if (c == "<") return have < want;
	if (c == String::utf8("\u2265") || c == ">=") return have >= want;
	return have <= want;
}

static int bp_upgrade_rec(Dictionary p_record, const std::vector<BpUpgradeRule> &p_rules, const Dictionary &p_levels,
		const UiCoreNative *p_self, const StringName &p_k_name) {
	int n = 0;
	if (bp_kind_of(p_record) == "blueprint_book") {
		Array pages = p_self->bp_pages(p_record);
		Array list;
		for (int64_t i = 0; i < pages.size(); ++i) {
			Array p = pages[i];
			Dictionary sub = p[1];
			n += bp_upgrade_rec(sub, p_rules, p_levels, p_self, p_k_name);
			list.append(sub);
		}
		p_self->bp_set_pages(p_record, list);
		return n;
	}
	Array ents = dict_list(p_self->bp_body(p_record).get("entities", Array()));
	for (int64_t i = 0; i < ents.size(); ++i) {
		Dictionary e = ents[i];
		const String nm = String(e.get(p_k_name, ""));
		const String quality = String(e.get("quality", "normal"));
		for (const BpUpgradeRule &rule : p_rules) {
			if (rule.from != nm || !bp_quality_matches(rule, quality, p_levels)) {
				continue;
			}
			if (!rule.to.is_empty()) {
				e[p_k_name] = rule.to;
				if (rule.to_quality == "normal") {
					e.erase("quality");
				} else if (!rule.to_quality.is_empty()) {
					e["quality"] = rule.to_quality;
				}
				n += 1;
			}
			break;
		}
	}
	return n;
}

int UiCoreNative::bp_upgrade(Dictionary p_record, const Dictionary &p_planner) const {
	std::vector<BpUpgradeRule> rules;
	Variant st_v = bp_body(p_planner).get("settings", Variant());
	Array mappers = st_v.get_type() == Variant::DICTIONARY ? dict_list(Dictionary(st_v).get("mappers", Array())) : Array();
	for (int64_t i = 0; i < mappers.size(); ++i) {
		Dictionary m = mappers[i];
		if (m.get("from", Variant()).get_type() == Variant::DICTIONARY && m.get("to", Variant()).get_type() == Variant::DICTIONARY) {
			Dictionary from_d = m["from"];
			Dictionary to_d = m["to"];
			BpUpgradeRule rule;
			rule.from = String(from_d.get(k_name, ""));
			rule.from_quality = String(from_d.get("quality", ""));
			rule.comparator = String(from_d.get("comparator", ""));
			rule.to = String(to_d.get(k_name, ""));
			rule.to_quality = String(to_d.get("quality", ""));
			rules.push_back(rule);
		}
	}
	Variant levels = p_planner.get("zenith_quality_levels", Variant());
	return bp_upgrade_rec(p_record, rules, levels.get_type() == Variant::DICTIONARY ? Dictionary(levels) : Dictionary(), this, k_name);
}

// ============================================================================
// rich_text.gd
// ============================================================================

Variant UiCoreNative::rich_color_of(const String &p_value) const {
	String val = p_value.strip_edges();
	if (val == "default" || val == "orange") return Color(1.0f, 0.63f, 0.259f);
	if (val == "red") return Color(1.0f, 0.166f, 0.141f);
	if (val == "green") return Color(0.173f, 0.824f, 0.25f);
	if (val == "blue") return Color(0.343f, 0.683f, 1.0f);
	if (val == "yellow") return Color(1.0f, 0.828f, 0.231f);
	if (val == "pink") return Color(1.0f, 0.5f, 0.818f);
	if (val == "purple") return Color(0.821f, 0.44f, 0.998f);
	if (val == "white") return Color(0.9f, 0.9f, 0.9f);
	if (val == "black") return Color(0.5f, 0.5f, 0.5f);
	if (val == "gray") return Color(0.7f, 0.7f, 0.7f);
	if (val == "brown") return Color(0.757f, 0.522f, 0.371f);
	if (val == "cyan") return Color(0.335f, 0.918f, 0.866f);
	if (val == "acid") return Color(0.708f, 0.996f, 0.134f);

	if (val.begins_with("#") && Color::html_is_valid(val)) {
		return Color::html(val);
	}
	PackedStringArray parts = val.split(",");
	if (parts.size() >= 3 && parts[0].strip_edges().is_valid_float()) {
		double r = parts[0].to_float();
		double g = parts[1].to_float();
		double b = parts[2].to_float();
		if (r > 1.0 || g > 1.0 || b > 1.0) {
			r /= 255.0;
			g /= 255.0;
			b /= 255.0;
		}
		return Color((float)r, (float)g, (float)b);
	}
	return Variant();
}

Array UiCoreNative::rich_parse(const String &p_text) const {
	Array out;
	std::vector<Variant> colors;
	std::vector<String> fonts;
	int64_t len = p_text.length();
	int64_t at = 0;

	auto text_token = [&](const String &s) {
		Dictionary d;
		d[k_t] = "text";
		d[k_s] = s;
		d[k_color] = colors.empty() ? Variant() : colors.back();
		d[k_font] = fonts.empty() ? String("") : fonts.back();
		return d;
	};

	int64_t pos = 0;
	while (pos < len) {
		int64_t open = p_text.find("[", pos);
		if (open < 0) {
			break;
		}
		int64_t close = p_text.find("]", open + 1);
		if (close < 0) {
			break;
		}
		// Match \[(/?)([a-z][a-z\-\.]*)(?:=([^\]]*))?\]
		int64_t p = open + 1;
		bool closing = false;
		if (p < close && p_text[p] == '/') {
			closing = true;
			++p;
		}
		if (p >= close || !is_ascii_alpha(p_text[p])) {
			pos = open + 1;
			continue;
		}
		int64_t tag_start = p;
		while (p < close && is_tag_char(p_text[p])) {
			++p;
		}
		String tag = p_text.substr(tag_start, p - tag_start);
		String value;
		if (p < close) {
			if (p_text[p] != '=') {
				pos = open + 1;
				continue;
			}
			value = p_text.substr(p + 1, close - (p + 1));
		}

		bool known = true;
		bool has_token = false;
		Dictionary token;
		int push_target = 0; // 1 = color, 2 = font
		Variant push_color;
		String push_font;
		int pop_target = 0; // 1 = color, 2 = font

		if ((closing && (tag == "color" || tag == "font")) || tag == ".color" || tag == ".font") {
			pop_target = tag.ends_with("color") ? 1 : 2;
		} else if (closing) {
			known = false;
		} else if (tag == "color") {
			Variant c = rich_color_of(value);
			known = c.get_type() != Variant::NIL;
			if (known) {
				push_target = 1;
				push_color = c;
			}
		} else if (tag == "font") {
			push_target = 2;
			push_font = value.contains("bold") ? "bold" : (value.contains("semibold") ? "semibold" : "");
		} else if (tag == "gps") {
			PackedStringArray parts = value.split(",");
			known = parts.size() >= 2 && parts[0].strip_edges().is_valid_float() && parts[1].strip_edges().is_valid_float();
			if (known) {
				has_token = true;
				token[k_t] = "gps";
				token[k_at] = Vector2((float)parts[0].to_float(), (float)parts[1].to_float());
				token[k_surface] = parts.size() > 2 ? parts[2].strip_edges() : String("");
			}
		} else if (tag == "train" || tag == "train-stop") {
			known = value.strip_edges().is_valid_int();
			if (known) {
				has_token = true;
				token[k_t] = tag;
				token[k_id] = value.to_int();
			}
		} else if (tag == "tooltip") {
			// [tooltip=text,locale-key]: a key has no comma, the text may.
			int64_t comma = value.rfind(",");
			known = comma > 0 && comma + 1 < value.length();
			if (known) {
				has_token = true;
				set_dict(token, text_token(value.substr(0, comma)));
				token[k_tip] = value.substr(comma + 1).strip_edges();
			}
		} else if (is_icon_tag(tag)) {
			String nm = tag == "space-age" ? tag : value;
			String quality;
			int64_t comma = value.find(",");
			if (comma >= 0) {
				nm = value.substr(0, comma);
				String rest = value.substr(comma + 1);
				if (rest.begins_with("quality=")) {
					quality = rest.substr(8);
				}
			}
			String kind = tag;
			if (tag == "img") {
				int64_t slash = nm.find("/");
				if (slash < 0) {
					slash = nm.find(".");
					if (slash > 0 && !is_icon_tag(nm.substr(0, slash))) {
						slash = -1;
					}
				}
				if (slash > 0) {
					kind = nm.substr(0, slash);
					nm = nm.substr(slash + 1);
				} else {
					kind = "item";
				}
			}
			known = !nm.is_empty();
			if (known) {
				has_token = true;
				token[k_t] = "icon";
				token[k_kind] = kind;
				token[k_name] = nm;
				token[k_quality] = quality;
			}
		} else {
			known = false;
		}

		if (!known) {
			pos = open + 1;
			continue;
		}
		if (open > at) {
			out.append(text_token(p_text.substr(at, open - at)));
		}
		if (has_token) {
			out.append(token);
		}
		if (push_target == 1) {
			colors.push_back(push_color);
		} else if (push_target == 2) {
			fonts.push_back(push_font);
		}
		if (pop_target == 1 && !colors.empty()) {
			colors.pop_back();
		} else if (pop_target == 2 && !fonts.empty()) {
			fonts.pop_back();
		}
		at = close + 1;
		pos = at;
	}
	if (at < len) {
		out.append(text_token(p_text.substr(at)));
	}
	return out;
}

bool UiCoreNative::rich_has_tags(const String &p_text) const {
	if (!p_text.contains("[")) {
		return false;
	}
	Array toks = rich_parse(p_text);
	for (int64_t i = 0; i < toks.size(); ++i) {
		Dictionary tok = toks[i];
		if (String(tok[k_t]) != "text" || tok[k_color].get_type() != Variant::NIL || !String(tok[k_font]).is_empty() || tok.has(k_tip)) {
			return true;
		}
	}
	return false;
}

Array UiCoreNative::rich_gps_of(const Variant &p_meta) const {
	String s = String(p_meta);
	if (!s.begins_with("gps:")) {
		return Array();
	}
	PackedStringArray p = s.substr(4).split(",");
	if (p.size() < 2) {
		return Array();
	}
	Array out;
	out.append(Vector2((float)p[0].to_float(), (float)p[1].to_float()));
	out.append(p.size() > 2 ? p[2] : String(""));
	return out;
}

String UiCoreNative::rich_plain(const String &p_text, const Callable &p_pretty_fn) const {
	Array toks = rich_parse(p_text);
	String out;
	for (int64_t i = 0; i < toks.size(); ++i) {
		Dictionary tok = toks[i];
		String t = String(tok[k_t]);
		if (t == "text") {
			out += String(tok[k_s]);
		} else if (t == "icon") {
			// A special-item's name is a whole blueprint string.
			String nm = String(tok[k_kind]) == "special-item" ? String("blueprint") : String(tok[k_name]);
			out += String("[") + call_pretty(p_pretty_fn, nm) + String("]");
		} else if (t == "gps") {
			Vector2 at = tok[k_at];
			char buf[64];
			std::snprintf(buf, sizeof(buf), "[%d, %d]", (int)std::round(at.x), (int)std::round(at.y));
			out += String::utf8(buf);
		} else {
			char buf[64];
			std::snprintf(buf, sizeof(buf), " %lld]", (long long)(int64_t)tok[k_id]);
			out += String("[") + t + String::utf8(buf);
		}
	}
	return out;
}

// ============================================================================
// info_text.gd
// ============================================================================

String UiCoreNative::info_num(double p_v) const {
	return fmt_num_double(p_v);
}

String UiCoreNative::info_si(double p_v, const String &p_unit) const {
	static const double k_steps[4] = { 1e12, 1e9, 1e6, 1e3 };
	static const char *const k_pfx[4] = { "T", "G", "M", "k" };
	double av = std::abs(p_v);
	for (int i = 0; i < 4; ++i) {
		if (av >= k_steps[i]) {
			return fmt_num_double(p_v / k_steps[i]) + " " + String::utf8(k_pfx[i]) + p_unit;
		}
	}
	return fmt_num_double(p_v) + " " + p_unit;
}

String UiCoreNative::info_seconds(double p_s) const {
	if (p_s < 60.0) {
		return fmt_num_double(p_s) + "s";
	}
	int64_t t = (int64_t)std::round(p_s);
	char buf[64];
	if (t < 3600) {
		if (t % 60 != 0) {
			std::snprintf(buf, sizeof(buf), "%lldm %llds", (long long)(t / 60), (long long)(t % 60));
		} else {
			std::snprintf(buf, sizeof(buf), "%lldm", (long long)(t / 60));
		}
		return String::utf8(buf);
	}
	std::snprintf(buf, sizeof(buf), "%lldh %lldm", (long long)(t / 3600), (long long)((t % 3600) / 60));
	return String::utf8(buf);
}

String UiCoreNative::info_amount_text(double p_amount, const Array &p_fine) const {
	if (p_fine.size() < 3) {
		return fmt_num_double(p_amount) + String::utf8(" \xC3\x97 ");
	}
	double chance = (double)p_fine[0];
	double lo = (double)p_fine[1];
	double hi = (double)p_fine[2];
	String text = chance < 1.0 ? (fmt_num_double(chance * 100.0) + String::utf8("% \xC3\x97 ")) : String();
	if (hi != lo) {
		return text + fmt_num_double(lo) + "-" + fmt_num_double(hi) + String::utf8(" \xC3\x97 ");
	}
	if (chance < 1.0 && lo == 1.0) {
		return text;
	}
	return text + fmt_num_double(lo) + String::utf8(" \xC3\x97 ");
}

bool UiCoreNative::info_tooltip_health(const Dictionary &p_d, bool p_tooltip_full) const {
	if (p_tooltip_full) {
		return true;
	}
	if (p_d.has("hres")) {
		return (int64_t)p_d["hres"] == 1;
	}
	return is_military_type(String(p_d.get(k_type, "")));
}

Array UiCoreNative::info_entity_lines(const Dictionary &p_d, bool p_tooltip, bool p_tooltip_full, const Callable &p_pretty_fn) const {
	bool health = !p_tooltip || info_tooltip_health(p_d, p_tooltip_full);
	Array lines;
	auto add1 = [&](const String &txt) {
		Array row;
		row.append(txt);
		lines.append(row);
	};
	if (p_d.has("craft")) {
		add1("Crafting speed: " + fmt_num_double((double)p_d["craft"]));
	}
	if (p_d.has("mine_speed")) {
		add1("Mining speed: " + fmt_num_double((double)p_d["mine_speed"]) + "/s");
	}
	if (p_d.has("belt")) {
		add1("Speed: " + fmt_num_double((double)p_d["belt"]) + " items/s");
	}
	if (p_d.has("research")) {
		add1("Research speed: " + fmt_num_double((double)p_d["research"]));
	}
	if (p_d.has("rot")) {
		add1("Rotation speed: " + fmt_num_double((double)p_d["rot"]) + String::utf8("\xC2\xB0/s"));
	}
	if (p_d.has("energy")) {
		String etype = String(p_d.get("etype", ""));
		String text = "Energy consumption: " + info_si((double)p_d["energy"], "W");
		if (etype == "burner" || etype == "heat" || etype == "fluid") {
			text += " (" + etype + ")";
		}
		add1(text);
	}
	if (p_d.has("drain")) {
		add1("Drain: " + info_si((double)p_d["drain"], "W"));
	}
	if (p_d.has("power")) {
		add1("Maximum power output: " + info_si((double)p_d["power"], "W"));
	}
	if (p_d.get("poll", Variant()).get_type() == Variant::DICTIONARY) {
		Dictionary poll = p_d["poll"];
		Array pkeys = poll.keys();
		for (int64_t i = 0; i < pkeys.size(); ++i) {
			Variant pk = pkeys[i];
			double v = (double)poll[pk];
			if (v != 0.0) {
				String pks = String(pk);
				String pname = (pks == "pollution") ? String("Pollution") : call_pretty(p_pretty_fn, pks);
				add1(pname + ": " + fmt_num_double(v) + "/m");
			}
		}
	}
	if (p_d.has("modules")) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Module slots: %lld", (long long)(int64_t)p_d["modules"]);
		add1(String::utf8(buf));
	}
	if (p_d.has("fuels") && p_d["fuels"].get_type() == Variant::ARRAY) {
		Array fuels = p_d["fuels"];
		PackedStringArray names;
		for (int64_t i = 0; i < fuels.size(); ++i) {
			names.append(call_pretty(p_pretty_fn, String(fuels[i])) + " fuel");
		}
		add1("Fuel: " + String(", ").join(names));
	}
	if (p_d.has("hp") && health) {
		add1("Health: " + fmt_num_double((double)p_d["hp"]));
	}
	if (health && p_d.get("res", Variant()).get_type() == Variant::ARRAY) {
		Array res = p_d["res"];
		Color stat_col(0.85f, 0.85f, 0.85f);
		for (int64_t i = 0; i < res.size(); ++i) {
			if (res[i].get_type() == Variant::ARRAY) {
				Array r = res[i];
				if (r.size() >= 3) {
					Array row;
					row.append("  " + call_pretty(p_pretty_fn, String(r[0])) + ": " + fmt_num_double((double)r[1]) + "/" + fmt_num_double((double)r[2]) + "%");
					row.append(String(""));
					row.append(stat_col);
					lines.append(row);
				}
			}
		}
	}
	if (p_d.has("range")) {
		add1("Range: " + fmt_num_double((double)p_d["range"]));
	}
	if (p_d.has("supply")) {
		String sv = fmt_num_double((double)p_d["supply"]);
		add1("Supply area: " + sv + String::utf8("\xC3\x97") + sv);
	}
	if (p_d.has("wire")) {
		add1("Wire reach: " + fmt_num_double((double)p_d["wire"]));
	}
	if (p_d.has("under")) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Max. underground distance: %lld", (long long)(int64_t)p_d["under"]);
		add1(String::utf8(buf));
	}
	if (p_d.has("mradius")) {
		String mv = fmt_num_double((double)p_d["mradius"]);
		add1("Mining area: " + mv + String::utf8("\xC3\x97") + mv);
	}
	if (p_d.has("inv")) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Storage size: %lld", (long long)(int64_t)p_d["inv"]);
		add1(String::utf8(buf));
	}
	if (p_d.has("speed")) {
		add1("Speed: " + fmt_num_double((double)p_d["speed"] * 3.6) + " km/h");
	}
	if (p_d.get("size", Variant()).get_type() == Variant::ARRAY) {
		Array sz = p_d["size"];
		if (sz.size() == 2 && (int64_t)sz[0] > 0) {
			char buf[64];
			std::snprintf(buf, sizeof(buf), "Size: %lld\xC3\x97%lld", (long long)(int64_t)sz[0], (long long)(int64_t)sz[1]);
			add1(String::utf8(buf));
		}
	}
	return lines;
}

Array UiCoreNative::info_item_lines(const Dictionary &p_d, bool p_tooltip, bool p_tooltip_full, const Callable &p_pretty_fn) const {
	Array lines;
	auto add1 = [&](const String &txt) {
		Array row;
		row.append(txt);
		lines.append(row);
	};
	if (p_d.has("fuel")) {
		add1("Fuel value: " + info_si((double)p_d["fuel"], "J"));
		if (p_d.has("facc") && !is_equal_approx_gd((double)p_d["facc"], 1.0)) {
			add1("Vehicle acceleration: " + fmt_num_double((double)p_d["facc"] * 100.0) + "%");
		}
		if (p_d.has("ftop") && !is_equal_approx_gd((double)p_d["ftop"], 1.0)) {
			add1("Vehicle top speed: " + fmt_num_double((double)p_d["ftop"] * 100.0) + "%");
		}
	}
	if (p_d.get("module", Variant()).get_type() == Variant::DICTIONARY) {
		Dictionary fx = p_d["module"];
		static const char *const k_keys[5] = { "speed", "productivity", "consumption", "pollution", "quality" };
		static const char *const k_labels[5] = { "Speed", "Productivity", "Energy consumption", "Pollution", "Quality" };
		Color green_text(0.53f, 0.85f, 0.55f);
		Color red_text(1.0f, 136.0f / 255.0f, 136.0f / 255.0f);
		for (int i = 0; i < 5; ++i) {
			String k = String::utf8(k_keys[i]);
			if (fx.has(k) && (double)fx[k] != 0.0) {
				double v = (double)fx[k] * (i == 4 ? 10.0 : 100.0);
				bool bad_dir = (i == 2 || i == 3);
				bool good = (v > 0.0) != bad_dir;
				Array row;
				row.append(String::utf8(k_labels[i]) + ": " + (v > 0.0 ? "+" : "") + fmt_num_double(v) + "%");
				row.append(String(""));
				row.append(good ? green_text : red_text);
				lines.append(row);
			}
		}
	}
	if (p_d.has("ammo")) {
		add1("Ammo category: " + call_pretty(p_pretty_fn, String(p_d["ammo"])));
	}
	if (p_d.has("mag")) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Magazine size: %lld", (long long)(int64_t)p_d["mag"]);
		add1(String::utf8(buf));
	}
	if (p_d.get("dmg", Variant()).get_type() == Variant::ARRAY) {
		Array dmgs = p_d["dmg"];
		for (int64_t i = 0; i < dmgs.size(); ++i) {
			if (dmgs[i].get_type() == Variant::ARRAY) {
				Array hit = dmgs[i];
				if (hit.size() >= 2) {
					add1("Damage: " + fmt_num_double((double)hit[1]) + " " + call_pretty(p_pretty_fn, String(hit[0])));
				}
			}
		}
	}
	if (p_d.has("arange")) {
		add1("Range: " + fmt_num_double((double)p_d["arange"]));
	}
	if (p_d.has("arate")) {
		add1("Shooting speed: " + fmt_num_double((double)p_d["arate"]) + "/s");
	}
	if (p_d.has("bonus")) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Inventory bonus: +%lld slots", (long long)(int64_t)p_d["bonus"]);
		add1(String::utf8(buf));
	}
	if (p_d.get("grid", Variant()).get_type() == Variant::ARRAY) {
		Array grid = p_d["grid"];
		if (grid.size() == 2) {
			char buf[64];
			std::snprintf(buf, sizeof(buf), "Equipment grid: %lld\xC3\x97%lld", (long long)(int64_t)grid[0], (long long)(int64_t)grid[1]);
			add1(String::utf8(buf));
		}
	}
	if (p_d.has("spoil")) {
		add1("Spoil time: " + info_seconds((double)p_d["spoil"] / 60.0));
		if (p_d.has("spoil_to")) {
			String st = String(p_d["spoil_to"]);
			Array row;
			row.append("Spoils into " + call_pretty(p_pretty_fn, st));
			row.append(st);
			lines.append(row);
		}
	}
	if (p_d.has("stack")) {
		char buf[64];
		std::snprintf(buf, sizeof(buf), "Stack size: %lld", (long long)(int64_t)p_d["stack"]);
		add1(String::utf8(buf));
	}
	if (p_d.has("weight") && (double)p_d["weight"] > 0.0) {
		add1("Weight: " + fmt_num_double((double)p_d["weight"] / 1000.0) + " kg");
	}
	if (p_d.get("res", Variant()).get_type() == Variant::ARRAY) {
		Array res = p_d["res"];
		Color stat_col(0.85f, 0.85f, 0.85f);
		for (int64_t i = 0; i < res.size(); ++i) {
			if (res[i].get_type() == Variant::ARRAY) {
				Array r = res[i];
				if (r.size() >= 3) {
					Array row;
					row.append("  " + call_pretty(p_pretty_fn, String(r[0])) + ": " + fmt_num_double((double)r[1]) + "/" + fmt_num_double((double)r[2]) + "%");
					row.append(String(""));
					row.append(stat_col);
					lines.append(row);
				}
			}
		}
	}
	if (p_d.get("entity", Variant()).get_type() == Variant::DICTIONARY) {
		Array elines = info_entity_lines(p_d["entity"], p_tooltip, p_tooltip_full, p_pretty_fn);
		for (int64_t i = 0; i < elines.size(); ++i) {
			lines.append(elines[i]);
		}
	}
	return lines;
}

String UiCoreNative::info_trigger_text(const Array &p_detail, const String &p_trigger,
		const Callable &p_pretty_fn, const Callable &p_entity_fn) const {
	String t = p_detail.size() > 0 ? String(p_detail[0]) : p_trigger;
	String target = p_detail.size() > 1 ? String(p_detail[1]) : String("");
	int64_t count = p_detail.size() > 2 ? (int64_t)p_detail[2] : 1;
	String what = !target.is_empty() ? call_pretty(p_pretty_fn, target) : String("");
	char buf[64];
	if (t == "craft-item") {
		if (count > 1) {
			std::snprintf(buf, sizeof(buf), "Craft %lld \xC3\x97 ", (long long)count);
			return String::utf8(buf) + what;
		}
		return "Craft " + what;
	}
	if (t == "craft-fluid") {
		if (count > 1) {
			std::snprintf(buf, sizeof(buf), "Produce %lld \xC3\x97 ", (long long)count);
			return String::utf8(buf) + what;
		}
		return "Produce " + what;
	}
	if (t == "mine-entity") {
		return "Mine " + call_pretty(p_entity_fn, target);
	}
	if (t == "build-entity") {
		return "Build " + call_pretty(p_entity_fn, target);
	}
	if (t == "capture-spawner") {
		return "Capture a spawner";
	}
	if (t == "send-item-to-orbit") {
		return "Launch " + what + " into orbit";
	}
	if (t == "create-space-platform") {
		return "Create a space platform";
	}
	if (t == "scripted") {
		return "Unlocked by a script";
	}
	return t.replace("-", " ").capitalize() + (!what.is_empty() ? (" " + what) : String(""));
}

Array UiCoreNative::info_effect_line(const Array &p_e, const Callable &p_recipe_fn,
		const Callable &p_pretty_fn, const Callable &p_mod_desc_fn) const {
	Array out;
	if (p_e.size() < 2) {
		out.append(String(""));
		out.append(String(""));
		return out;
	}
	String t = String(p_e[0]);
	String target = String(p_e[1]);
	if (t == "unlock-recipe") {
		out.append(call_pretty(p_recipe_fn, target));
		out.append(target);
		return out;
	}
	double v = p_e.size() > 2 ? (double)p_e[2] : 0.0;
	String phrase;
	if (t == "unlock-circuit-network") {
		phrase = "Unlocks circuit network.";
	} else if (t == "cliff-deconstruction-enabled") {
		phrase = "Allows the deconstruction planner, rail planner and forced building mode to mark cliffs for deconstruction.";
	} else if (t == "mining-with-fluid") {
		phrase = "Allows the usage of fluid in mining drills.";
	} else if (t == "vehicle-logistics") {
		phrase = "Unlocks vehicle logistics.";
	} else if (p_mod_desc_fn.is_valid()) {
		String key = t;
		if (t == "ammo-damage") key = target + "-damage-bonus";
		else if (t == "gun-speed") key = target + "-shooting-speed-bonus";
		else if (t == "turret-attack") key = target + "-attack-bonus";
		phrase = String(p_mod_desc_fn.call(key));
	}
	if (!phrase.is_empty()) {
		if (!phrase.contains("__1__")) {
			out.append(phrase);
			out.append(String(""));
			return out;
		}
		String shown = is_effect_count(t) ? fmt_num_double(v) : (fmt_num_double(v * 100.0) + "%");
		String plus = (v >= 0.0 ? "+" : "") + shown;
		out.append(phrase.replace("+__1__", plus).replace("__1__", shown));
		out.append(String(""));
		return out;
	}
	String words = t.replace("-", " ");
	String text = words.substr(0, 1).to_upper() + words.substr(1);
	if (!target.is_empty()) {
		text += " (" + call_pretty(p_pretty_fn, target) + ")";
	}
	if (v != 0.0) {
		text += ": " + String(v > 0.0 ? "+" : "") + fmt_num_double(v * 100.0) + "%";
	}
	out.append(text);
	out.append(String(""));
	return out;
}

// ============================================================================
// smooth_bar.gd
// ============================================================================
// state layout (12 doubles):
// 0: value, 1: _rate, 2: _learnt, 3: _learnt_any, 4: _given, 5: _checked,
// 6: _gap, 7: _last, 8: _last_ms, 9: _last_tick, 10: _was_running, 11: _ticks_per_s

PackedFloat64Array UiCoreNative::smooth_bar_report(const PackedFloat64Array &p_state, double p_v, double p_per_second,
		bool p_running, int64_t p_now_ms, int64_t p_tick, bool p_wraps, int64_t p_wait_ms, bool p_rises) const {
	PackedFloat64Array st = p_state;
	if (st.size() < 12) {
		st.resize(12);
		st[0] = -1.0;
		st[1] = 0.0;
		st[2] = 0.0;
		st[3] = 0.0;
		st[4] = 0.0;
		st[5] = 0.0;
		st[6] = 0.0;
		st[7] = -1.0;
		st[8] = 0.0;
		st[9] = 0.0;
		st[10] = 0.0;
		st[11] = 60.0;
	}
	double *w = st.ptrw();
	double v = std::clamp(p_v, 0.0, 1.0);
	double value = w[0];
	double rate = w[1];
	double learnt = w[2];
	bool learnt_any = w[3] > 0.5;
	double gap_state = w[6];
	double last = w[7];
	int64_t last_ms = (int64_t)w[8];
	int64_t last_tick = (int64_t)w[9];
	bool was_running = w[10] > 0.5;
	double ticks_per_s = w[11] >= 1.0 ? w[11] : 60.0;
	bool checked = w[5] > 0.5;

	double dt = (double)(p_now_ms - last_ms) / 1000.0;
	bool recent = last >= 0.0 && dt > 0.05 && dt * 1000.0 < (double)p_wait_ms;
	if (recent && p_tick > last_tick) {
		double inst = std::clamp((double)(p_tick - last_tick) / dt, 1.0, 600.0);
		ticks_per_s = ticks_per_s + (inst - ticks_per_s) * 0.3;
	}
	if (p_per_second < 0.0 && recent && p_running && was_running) {
		double d = v - last;
		if (p_wraps) {
			d -= std::floor(d);
		}
		if (p_wraps || (p_rises && d >= 0.0) || (!p_rises && d <= 0.02)) {
			double inst_rate = d / dt;
			learnt = learnt_any ? (learnt + (inst_rate - learnt) * 0.5) : inst_rate;
			learnt_any = true;
		}
	}
	bool given = p_per_second >= 0.0;
	double new_rate = given ? (p_per_second * ticks_per_s / 60.0) : learnt;
	if (!p_running) {
		new_rate = 0.0;
	}
	bool rate_changed = std::abs(new_rate - rate) > 0.001;
	rate = new_rate;
	last = v;
	last_ms = p_now_ms;
	last_tick = p_tick;
	was_running = p_running;

	if (value < 0.0 || !p_running) {
		value = v;
		gap_state = 0.0;
		checked = true;
	} else {
		double gap = v - value;
		if (p_wraps) {
			gap -= std::round(gap);
		}
		if (std::abs(gap) > 0.25) {
			value = v;
			gap_state = 0.0;
			checked = false;
		} else if (!given || !checked || rate_changed) {
			gap_state = gap;
			checked = true;
		}
	}

	w[0] = value;
	w[1] = rate;
	w[2] = learnt;
	w[3] = learnt_any ? 1.0 : 0.0;
	w[4] = given ? 1.0 : 0.0;
	w[5] = checked ? 1.0 : 0.0;
	w[6] = gap_state;
	w[7] = last;
	w[8] = (double)last_ms;
	w[9] = (double)last_tick;
	w[10] = was_running ? 1.0 : 0.0;
	w[11] = ticks_per_s;
	return st;
}

PackedFloat64Array UiCoreNative::smooth_bar_advance(const PackedFloat64Array &p_state, double p_delta,
		int64_t p_now_ms, bool p_wraps, int64_t p_wait_ms) const {
	PackedFloat64Array st = p_state;
	if (st.size() < 12) {
		return st;
	}
	double *w = st.ptrw();
	double value = w[0];
	if (value < 0.0) {
		return st;
	}
	int64_t last_ms = (int64_t)w[8];
	if (p_now_ms - last_ms < p_wait_ms) {
		value += w[1] * p_delta;
	}
	double take = w[6] * (1.0 - std::exp(-p_delta * 8.0));
	value += take;
	w[6] -= take;
	if (p_wraps) {
		// Exactly 1 on a standing machine is a finished craft waiting for room (output full): it stays
		// full, as Factorio shows it. A running one comes round to 0.
		if (value > 1.0 || (value >= 1.0 && w[10] > 0.5)) {
			value = std::fmod(value, 1.0);
			w[5] = 0.0;
		} else if (value < 0.0) {
			value += 1.0;
		}
	} else {
		value = std::clamp(value, 0.0, 1.0);
	}
	w[0] = value;
	return st;
}

// ============================================================================
// pins.gd & pins_hud.gd
// ============================================================================

String UiCoreNative::pins_distance_text(double p_d) const {
	char buf[64];
	if (p_d >= 1000.0) {
		std::snprintf(buf, sizeof(buf), "%.1f km", p_d / 1000.0);
		return String::utf8(buf);
	}
	std::snprintf(buf, sizeof(buf), "%lld m", (long long)std::llround(p_d));
	return String::utf8(buf);
}

Dictionary UiCoreNative::pins_place_near(const Array &p_list, Vector2 p_at, int p_si, double p_near_dist) const {
	Dictionary best;
	double best_d = p_near_dist * p_near_dist;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary pin = p_list[i];
		if ((int)pin.get(k_u, 0) == 0 && (int)pin.get(k_si, 0) == p_si) {
			Vector2 pat = pin.get(k_at, Vector2());
			double d = pat.distance_squared_to(p_at);
			if (d <= best_d) {
				best_d = d;
				best = pin;
			}
		}
	}
	return best;
}

Dictionary UiCoreNative::pins_by_index(const Array &p_list, int p_index) const {
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary pin = p_list[i];
		if ((int)pin.get(k_i, -1) == p_index) {
			return pin;
		}
	}
	return Dictionary();
}

Dictionary UiCoreNative::pins_of_unit(const Array &p_list, int p_unit) const {
	if (p_unit <= 0) {
		return Dictionary();
	}
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary pin = p_list[i];
		if ((int)pin.get(k_u, 0) == p_unit) {
			return pin;
		}
	}
	return Dictionary();
}

bool UiCoreNative::pins_apply_pinp(Array p_list, const Variant &p_msg_l, const Variant &p_msg_g) const {
	if (p_msg_l.get_type() == Variant::ARRAY) {
		Array arr = p_msg_l;
		for (int64_t i = 0; i < arr.size(); ++i) {
			if (arr[i].get_type() != Variant::ARRAY) {
				continue;
			}
			Array rec = arr[i];
			if (rec.size() >= 4) {
				Dictionary pin = pins_of_unit(p_list, (int)rec[0]);
				if (!pin.is_empty()) {
					pin[k_at] = Vector2((float)((int64_t)rec[1]), (float)((int64_t)rec[2])) / 256.0f;
					pin[k_si] = (int)rec[3];
				}
			}
		}
	}
	bool lost = false;
	if (p_msg_g.get_type() == Variant::ARRAY) {
		Array gone = p_msg_g;
		std::unordered_set<int> gone_units;
		for (int64_t i = 0; i < gone.size(); ++i) {
			int u = (int)gone[i];
			if (u > 0) {
				gone_units.insert(u);
			}
		}
		if (!gone_units.empty()) {
			for (int64_t i = p_list.size() - 1; i >= 0; --i) {
				if (p_list[i].get_type() != Variant::DICTIONARY) {
					continue;
				}
				Dictionary pin = p_list[i];
				if (bool(pin.get(k_m, false)) && gone_units.count((int)pin.get(k_u, 0))) {
					p_list.remove_at(i);
					lost = true;
				}
			}
		}
	}
	return lost;
}

Vector2 UiCoreNative::pins_edge_point(Rect2 p_view, Vector2 p_p, double p_inset) const {
	double max_inset = std::min<double>(p_inset, std::min<double>(p_view.size.x, p_view.size.y) * 0.45);
	Rect2 inner = p_view.grow((float)-max_inset);
	Vector2 c = inner.get_center();
	Vector2 d = p_p - c;
	if (d.length_squared() < 1e-6f) {
		return c;
	}
	Vector2 half = inner.size * 0.5f;
	double t = 1e30;
	if (std::abs(d.x) > 1e-6f) {
		t = std::min<double>(t, (double)half.x / (double)std::abs(d.x));
	}
	if (std::abs(d.y) > 1e-6f) {
		t = std::min<double>(t, (double)half.y / (double)std::abs(d.y));
	}
	return c + d * (float)std::min<double>(t, 1.0);
}

Array UiCoreNative::pins_unproject_3d(const Transform3D &p_cam_xform, const Projection &p_cam_proj, double p_cam_near,
		const Transform2D &p_to_self, Vector2 p_view_size, Vector3 p_world_pos) const {
	Array out;
	Vector3 local = p_cam_xform.xform_inv(p_world_pos);
	// Camera looks down -Z; is_position_behind is eyedir.dot(p - origin) < near <=> -local.z < near
	if (-local.z < (float)p_cam_near) {
		Vector2 d(local.x, -local.y);
		if (d.length_squared() < 1e-6f) {
			d = Vector2(0.0f, 1.0f);
		} else {
			d = d.normalized();
		}
		out.append(p_view_size * 0.5f + d * 1e6f);
		out.append(false);
		return out;
	}
	Vector4 clip = p_cam_proj.xform(Vector4(local.x, local.y, local.z, 1.0f));
	float w = std::abs(clip.w) >= 1e-6f ? clip.w : (clip.w >= 0.0f ? 1e-6f : -1e-6f);
	float ndc_x = clip.x / w;
	float ndc_y = clip.y / w;
	Vector2 vp_pos((ndc_x * 0.5f + 0.5f) * p_view_size.x, (-ndc_y * 0.5f + 0.5f) * p_view_size.y);
	out.append(p_to_self.xform(vp_pos));
	out.append(true);
	return out;
}

Dictionary UiCoreNative::pins_pack_hud(const Array &p_pins_list, int p_shown_si, bool p_has_char, Vector2 p_char_at,
		const PackedVector2Array &p_resolved_positions, const PackedFloat64Array &p_world_heights,
		bool p_map_open, const PackedVector2Array &p_map_screen_pts,
		const Transform3D &p_cam_xform, const Projection &p_cam_proj, double p_cam_near,
		const Transform2D &p_to_self, Vector2 p_view_size, double p_ui_scale) const {
	Dictionary result;
	Array markers;
	Array arrows;
	Array hits;
	bool drew = false;

	int64_t count = p_pins_list.size();
	if (p_resolved_positions.size() < count) {
		count = p_resolved_positions.size();
	}
	if (p_map_open && p_map_screen_pts.size() < count) {
		count = p_map_screen_pts.size();
	}
	if (!p_map_open && p_world_heights.size() < count) {
		count = p_world_heights.size();
	}

	Rect2 view(Vector2(), p_view_size);
	Vector2 view_center = view.get_center();
	float scale_f = (float)p_ui_scale;
	float edge_px = (float)std::round(34.0 * p_ui_scale);
	Vector2 arrow_sz(21.0f * scale_f, 27.5f * scale_f);
	float reach = std::max(arrow_sz.x, arrow_sz.y);
	float pad14 = (float)std::round(14.0 * p_ui_scale);
	float step16 = (float)std::round(16.0 * p_ui_scale);
	float off6 = (float)std::round(6.0 * p_ui_scale);
	float off4 = (float)std::round(4.0 * p_ui_scale);

	const Vector2 *res_ptr = p_resolved_positions.ptr();
	const Vector2 *map_ptr = p_map_open ? p_map_screen_pts.ptr() : nullptr;
	const double *h_ptr = !p_map_open ? p_world_heights.ptr() : nullptr;

	for (int64_t idx = 0; idx < count; ++idx) {
		if (p_pins_list[idx].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary pin = p_pins_list[idx];
		int psi = (int)pin.get(k_si, 0);
		if (p_shown_si != 0 && psi != p_shown_si) {
			continue;
		}
		Vector2 at = res_ptr[idx];
		Vector2 p;
		bool in_front = true;
		if (p_map_open) {
			p = p_to_self.xform(map_ptr[idx]);
		} else {
			Vector3 world_p(at.x, (float)h_ptr[idx], at.y);
			Array proj = pins_unproject_3d(p_cam_xform, p_cam_proj, p_cam_near, p_to_self, p_view_size, world_p);
			p = proj[0];
			in_front = bool(proj[1]);
		}

		int pin_i = (int)pin.get(k_i, 0);
		String lbl = String(pin.get(k_lbl, ""));

		if (in_front && view.has_point(p)) {
			Rect2 body(p + Vector2(-17.0f, -52.0f) * scale_f, Vector2(34.0f, 52.0f) * scale_f);
			Dictionary m;
			m[k_i] = pin_i;
			m[k_p] = p;
			m["body"] = body;
			m[k_lbl] = lbl;
			m["lbl_y"] = body.position.y - off4;
			markers.append(m);
			Array hit;
			hit.append(pin_i);
			hit.append(body);
			hits.append(hit);
			drew = true;
		} else if (bool(pin.get(k_av, false))) {
			Vector2 edge_at = pins_edge_point(view, p, edge_px);
			Vector2 d = (p - view_center);
			if (d.length_squared() > 1e-6f) {
				d = d.normalized();
			}
			float angle = d.angle() + 1.5707963267948966f;
			Rect2 hit_rect(edge_at - Vector2(reach, reach) * 0.5f, Vector2(reach, reach));
			Vector2 text_at = edge_at - d * (reach * 0.5f + pad14);
			PackedStringArray lines;
			if (p_has_char) {
				lines.append(pins_distance_text((double)p_char_at.distance_to(at)));
			}
			if (!lbl.is_empty()) {
				lines.append(lbl);
			}
			Dictionary a;
			a[k_i] = pin_i;
			a[k_at] = edge_at;
			a["angle"] = angle;
			a["arrow_sz"] = arrow_sz;
			a["text_at"] = text_at;
			a["lines"] = lines;
			a["step16"] = step16;
			a["off6"] = off6;
			arrows.append(a);
			Array hit;
			hit.append(pin_i);
			hit.append(hit_rect);
			hits.append(hit);
			drew = true;
		}
	}

	result["markers"] = markers;
	result["arrows"] = arrows;
	result["hits"] = hits;
	result["drew"] = drew;
	return result;
}

// ============================================================================
// mod_owners.gd
// ============================================================================

Dictionary UiCoreNative::mod_owners_set_rows(const Array &p_rows) const {
	Dictionary owners;
	for (int64_t i = 0; i < p_rows.size(); ++i) {
		if (p_rows[i].get_type() != Variant::ARRAY) {
			continue;
		}
		Array row = p_rows[i];
		if (row.size() < 4 || row[3].get_type() != Variant::ARRAY) {
			continue;
		}
		Array chain;
		chain.append(String(row[0]));
		if (row[1].get_type() == Variant::ARRAY) {
			Array ch = row[1];
			for (int64_t j = 0; j < ch.size(); ++j) {
				chain.append(String(ch[j]));
			}
		}
		String kind = String(row[2]);
		Array names = row[3];
		for (int64_t j = 0; j < names.size(); ++j) {
			owners[kind + "/" + String(names[j])] = chain;
		}
	}
	return owners;
}

Array UiCoreNative::mod_owners_chain_of(const Dictionary &p_owners, const String &p_kind, const String &p_name) const {
	String k1 = p_kind;
	String k2;
	if (p_kind == "item") {
		k2 = "fluid";
	} else if (p_kind == "entity") {
		k2 = "item";
	}
	String key1 = k1 + "/" + p_name;
	if (p_owners.has(key1)) {
		return p_owners[key1];
	}
	if (!k2.is_empty()) {
		String key2 = k2 + "/" + p_name;
		if (p_owners.has(key2)) {
			return p_owners[key2];
		}
	}
	return Array();
}

String UiCoreNative::mod_owners_text(const Dictionary &p_owners, const String &p_kind,
		const String &p_name, const Callable &p_title_fn) const {
	if (p_name.is_empty() || p_owners.is_empty()) {
		return String();
	}
	Array chain = mod_owners_chain_of(p_owners, p_kind, p_name);
	if (chain.is_empty()) {
		return String();
	}
	PackedStringArray names;
	for (int64_t i = 0; i < chain.size(); ++i) {
		String m = String(chain[i]);
		names.append(p_title_fn.is_valid() ? String(p_title_fn.call(m)) : m);
	}
	return String::utf8(" \xE2\x80\xBA ").join(names);
}

// ============================================================================
// pedia_cache.gd & recipe_ahead.gd
// ============================================================================

bool UiCoreNative::pedia_is_cacheable_kind(const String &p_kind) const {
	return !p_kind.is_empty() && p_kind != "recipe" && p_kind != "technology";
}

Dictionary UiCoreNative::pedia_filter_pages(const Dictionary &p_pages) const {
	Dictionary kept;
	Array keys = p_pages.keys();
	for (int64_t i = 0; i < keys.size(); ++i) {
		String key = String(keys[i]);
		String kind = key.get_slice("/", 0);
		if (!pedia_is_cacheable_kind(kind)) {
			continue;
		}
		Variant entry = p_pages[keys[i]];
		if (entry.get_type() == Variant::DICTIONARY) {
			Dictionary ed = entry;
			if (bool(ed.get(k_found, false))) {
				kept[key] = ed;
			}
		}
	}
	return kept;
}

Dictionary UiCoreNative::pedia_validate_payload(const Variant &p_raw, int p_expected_version, const String &p_fp) const {
	if (p_raw.get_type() != Variant::DICTIONARY) {
		return Dictionary();
	}
	Dictionary d = p_raw;
	if ((int)d.get("v", 0) != p_expected_version || String(d.get("fp", "")) != p_fp) {
		return Dictionary();
	}
	Variant rg = d.get("groups", Variant());
	Variant ri = d.get("index", Variant());
	Variant rp = d.get("pages", Variant());
	Dictionary out;
	out["groups"] = rg.get_type() == Variant::ARRAY ? Array(rg) : Array();
	out["index"] = ri.get_type() == Variant::ARRAY ? Array(ri) : Array();
	out["pages"] = rp.get_type() == Variant::DICTIONARY ? pedia_filter_pages(rp) : Dictionary();
	return out;
}

PackedStringArray UiCoreNative::recipe_ahead_queue(const Array &p_recipes, const Array &p_pedia_index,
		const Dictionary &p_pedia_pages) const {
	HashSet<String> items;
	for (int64_t i = 0; i < p_pedia_index.size(); ++i) {
		if (p_pedia_index[i].get_type() == Variant::DICTIONARY) {
			Dictionary e = p_pedia_index[i];
			if (String(e.get(k_kind, "")) == "item") {
				items.insert(String(e.get(k_name, "")));
			}
		}
	}
	HashSet<String> seen;
	PackedStringArray first;
	PackedStringArray later;
	for (int64_t i = 0; i < p_recipes.size(); ++i) {
		if (p_recipes[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary r = p_recipes[i];
		Variant pv = r.get(k_products, Array());
		if (pv.get_type() != Variant::ARRAY) {
			continue;
		}
		Array prods = pv;
		bool is_hand = bool(r.get(k_hand, true));
		for (int64_t j = 0; j < prods.size(); ++j) {
			if (prods[j].get_type() != Variant::ARRAY) {
				continue;
			}
			Array p = prods[j];
			if (p.size() < 1) {
				continue;
			}
			String item = String(p[0]);
			if (seen.has(item)) {
				continue;
			}
			if (p_pedia_pages.has("item/" + item)) {
				continue;
			}
			if (!items.is_empty() && !items.has(item)) {
				continue;
			}
			seen.insert(item);
			if (is_hand) {
				first.append(item);
			} else {
				later.append(item);
			}
		}
	}
	first.append_array(later);
	return first;
}

// ============================================================================
// planner_model.gd
// ============================================================================

PackedStringArray UiCoreNative::planner_split_parts(const String &p_text, int p_part_size) const {
	PackedStringArray out;
	int step = std::max(1, p_part_size);
	int64_t len = p_text.length();
	for (int64_t off = 0; off < len; off += step) {
		out.append(p_text.substr(off, step));
	}
	return out;
}

String UiCoreNative::planner_join_parts(const Dictionary &p_parts) const {
	Array keys = p_parts.keys();
	std::vector<int64_t> sorted;
	sorted.reserve(keys.size());
	for (int64_t i = 0; i < keys.size(); ++i) {
		sorted.push_back((int64_t)keys[i]);
	}
	std::sort(sorted.begin(), sorted.end());
	String out;
	for (int64_t k : sorted) {
		out += String(p_parts[k]);
	}
	return out;
}

Array UiCoreNative::planner_unlocked_qualities(const Array &p_qualities) const {
	Array out;
	for (int64_t i = 0; i < p_qualities.size(); ++i) {
		if (p_qualities[i].get_type() == Variant::ARRAY) {
			Array q = p_qualities[i];
			if (q.size() >= 3 && bool(q[2])) {
				out.append(q[0]);
			}
		}
	}
	if (out.is_empty()) {
		out.append("normal");
	}
	return out;
}

Array UiCoreNative::planner_parse_bpl(const Variant &p_list) const {
	Array out;
	if (p_list.get_type() != Variant::ARRAY) {
		return out;
	}
	Array src = p_list;
	for (int64_t i = 0; i < src.size(); ++i) {
		if (src[i].get_type() == Variant::ARRAY) {
			Array r = src[i];
			if (r.size() >= 4) {
				Array row;
				row.append((int64_t)r[0]);
				row.append(String(r[1]));
				row.append(String(r[2]));
				row.append(r[3].get_type() == Variant::ARRAY ? Array(r[3]) : Array());
				out.append(row);
			}
		}
	}
	return out;
}

Array UiCoreNative::planner_parse_quals(const Variant &p_list) const {
	Array out;
	if (p_list.get_type() != Variant::ARRAY) {
		return out;
	}
	Array src = p_list;
	for (int64_t i = 0; i < src.size(); ++i) {
		if (src[i].get_type() == Variant::ARRAY) {
			Array r = src[i];
			if (r.size() >= 3) {
				Array row;
				row.append(String(r[0]));
				row.append((int64_t)r[1]);
				row.append((int64_t)r[2] == 1);
				out.append(row);
			}
		}
	}
	return out;
}

// ============================================================================
// map_search.gd
// ============================================================================

String UiCoreNative::map_search_clean(const String &p_text) const {
	return p_text.strip_edges().to_lower().substr(0, 60);
}

PackedVector2Array UiCoreNative::map_search_cell_edges(const Variant &p_keys_or_cells, int p_cell_size) const {
	PackedVector2Array out;
	std::vector<Vector2i> cells;
	std::unordered_set<int64_t> set;
	if (p_keys_or_cells.get_type() == Variant::DICTIONARY) {
		Dictionary d = p_keys_or_cells;
		Array keys = d.keys();
		cells.reserve(keys.size());
		for (int64_t i = 0; i < keys.size(); ++i) {
			Vector2i c = keys[i];
			cells.push_back(c);
			set.insert(key_2i(c.x, c.y));
		}
	} else if (p_keys_or_cells.get_type() == Variant::PACKED_INT32_ARRAY) {
		PackedInt32Array arr = p_keys_or_cells;
		int64_t n = arr.size();
		const int32_t *ptr = arr.ptr();
		cells.reserve(n / 2);
		for (int64_t i = 0; i + 1 < n; i += 2) {
			Vector2i c(ptr[i], ptr[i + 1]);
			cells.push_back(c);
			set.insert(key_2i(c.x, c.y));
		}
	}
	float cs = (float)p_cell_size;
	for (const Vector2i &c : cells) {
		float x0 = (float)c.x * cs;
		float y0 = (float)c.y * cs;
		float x1 = x0 + cs;
		float y1 = y0 + cs;
		if (!set.count(key_2i(c.x, c.y - 1))) {
			out.append(Vector2(x0, y0));
			out.append(Vector2(x1, y0));
		}
		if (!set.count(key_2i(c.x, c.y + 1))) {
			out.append(Vector2(x0, y1));
			out.append(Vector2(x1, y1));
		}
		if (!set.count(key_2i(c.x - 1, c.y))) {
			out.append(Vector2(x0, y0));
			out.append(Vector2(x0, y1));
		}
		if (!set.count(key_2i(c.x + 1, c.y))) {
			out.append(Vector2(x1, y0));
			out.append(Vector2(x1, y1));
		}
	}
	return out;
}

Array UiCoreNative::map_search_tags_matching(const Array &p_tags, const String &p_needle, const Callable &p_pretty_fn) const {
	Array out;
	for (int64_t i = 0; i < p_tags.size(); ++i) {
		if (p_tags[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		Dictionary tag = p_tags[i];
		String hay = (String(tag.get(k_text, "")) + " " + call_pretty(p_pretty_fn, String(tag.get(k_icon_name, "")))).to_lower();
		if (p_needle.is_empty() || hay.contains(p_needle)) {
			out.append(tag);
		}
	}
	return out;
}

Array UiCoreNative::map_search_unpack_found(const Dictionary &p_msg, const Callable &p_recipe_fn,
		const Callable &p_entity_fn, const Callable &p_plain_fn) const {
	Array found;
	if (p_msg.get("p", Variant()).get_type() == Variant::ARRAY) {
		Array ps = p_msg["p"];
		for (int64_t i = 0; i < ps.size(); ++i) {
			if (ps[i].get_type() != Variant::ARRAY) continue;
			Array r = ps[i];
			if (r.size() < 5) continue;
			PackedVector3Array boxes;
			if (r[4].get_type() == Variant::ARRAY) {
				Array flat = r[4];
				for (int64_t j = 0; j + 2 < flat.size(); j += 3) {
					boxes.append(Vector3((float)(double)flat[j] * 0.5f, (float)(double)flat[j + 1] * 0.5f, (float)(double)flat[j + 2]));
				}
			}
			String nm = String(r[0]);
			Dictionary row;
			row[k_kind] = "p";
			row[k_name] = nm;
			row[k_label] = call_pretty(p_recipe_fn, nm);
			row[k_at] = Vector2((float)(int64_t)r[1], (float)(int64_t)r[2]) / 256.0f;
			row[k_n] = (int64_t)r[3];
			row[k_boxes] = boxes;
			row[k_edges] = PackedVector2Array();
			row[k_cells] = Array();
			row[k_tag] = Dictionary();
			found.append(row);
		}
	}
	if (p_msg.get("res", Variant()).get_type() == Variant::ARRAY) {
		Array rs = p_msg["res"];
		for (int64_t i = 0; i < rs.size(); ++i) {
			if (rs[i].get_type() != Variant::ARRAY) continue;
			Array r = rs[i];
			if (r.size() < 5) continue;
			Array cells;
			PackedInt32Array key_coords;
			if (r[4].get_type() == Variant::ARRAY) {
				Array flat = r[4];
				for (int64_t j = 0; j + 2 < flat.size(); j += 3) {
					int64_t cy64 = (int64_t)flat[j];
					int64_t cx64 = (int64_t)flat[j + 1];
					int64_t run64 = (int64_t)flat[j + 2];
					if (std::abs(cy64) > (1LL << 24) || std::abs(cx64) > (1LL << 24)) continue;
					int32_t cy = (int32_t)cy64;
					int32_t cx = (int32_t)cx64;
					int32_t run = run64 < 0 ? 0 : (run64 > 4096 ? 4096 : (int32_t)run64);
					for (int32_t k = 0; k < run; ++k) {
						key_coords.append(cx + k);
						key_coords.append(cy);
					}
					cells.append(Rect2(Vector2((float)cx * 8.0f, (float)cy * 8.0f), Vector2((float)run * 8.0f, 8.0f)));
				}
			}
			String nm = String(r[0]);
			Dictionary row;
			row[k_kind] = "res";
			row[k_name] = nm;
			row[k_label] = call_pretty(p_entity_fn, nm);
			row[k_at] = Vector2((float)(int64_t)r[1], (float)(int64_t)r[2]) / 256.0f;
			row[k_n] = (int64_t)r[3];
			row[k_boxes] = PackedVector3Array();
			row[k_edges] = map_search_cell_edges(key_coords, 8);
			row[k_cells] = cells;
			row[k_tag] = Dictionary();
			found.append(row);
		}
	}
	if (p_msg.get("st", Variant()).get_type() == Variant::ARRAY) {
		Array sts = p_msg["st"];
		for (int64_t i = 0; i < sts.size(); ++i) {
			if (sts[i].get_type() != Variant::ARRAY) continue;
			Array r = sts[i];
			if (r.size() < 3) continue;
			Vector2 at((float)(int64_t)r[1] / 256.0f, (float)(int64_t)r[2] / 256.0f);
			String raw_lbl = String(r[0]);
			String lbl = p_plain_fn.is_valid() ? String(p_plain_fn.call(raw_lbl)) : rich_plain(raw_lbl, Callable());
			PackedVector3Array boxes;
			boxes.append(Vector3(at.x, at.y, 2.0f));
			Dictionary row;
			row[k_kind] = "st";
			row[k_name] = "train-stop";
			row[k_label] = lbl;
			row[k_at] = at;
			row[k_n] = 1;
			row[k_boxes] = boxes;
			row[k_edges] = PackedVector2Array();
			row[k_cells] = Array();
			row[k_tag] = Dictionary();
			found.append(row);
		}
	}
	return found;
}

Dictionary UiCoreNative::map_search_build(const Array &p_found, const Array &p_tags, const String &p_needle,
		Vector2 p_centre, const Dictionary &p_picked, const Callable &p_pretty_fn, const Callable &p_plain_fn) const {
	std::vector<Variant> production; // (a sort moves them: dict_set.h)
	std::vector<Variant> others;
	std::vector<Variant> stops;

	for (int64_t i = 0; i < p_found.size(); ++i) {
		if (p_found[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary copy = Dictionary(p_found[i]).duplicate();
		String kind = String(copy.get(k_kind, ""));
		if (kind == "p") {
			production.push_back(copy);
		} else if (kind == "st") {
			stops.push_back(copy);
		} else {
			others.push_back(copy);
		}
	}

	auto plain_call = [&](const String &s) -> String {
		return p_plain_fn.is_valid() ? String(p_plain_fn.call(s)) : rich_plain(s, p_pretty_fn);
	};

	std::vector<Variant> tag_rows;
	Array matched = map_search_tags_matching(p_tags, p_needle, p_pretty_fn);
	for (int64_t i = 0; i < matched.size(); ++i) {
		Dictionary tag = matched[i];
		Vector2 at = tag.get(k_position, Vector2());
		int found_grp = -1;
		for (int g = 0; g < (int)production.size(); ++g) {
			PackedVector3Array boxes = Dictionary(production[g]).get(k_boxes, PackedVector3Array());
			for (int64_t bi = 0; bi < boxes.size(); ++bi) {
				Vector3 b = boxes[bi];
				if (std::abs(at.x - b.x) <= b.z * 0.5f + 2.0f && std::abs(at.y - b.y) <= b.z * 0.5f + 2.0f) {
					found_grp = g;
					break;
				}
			}
			if (found_grp >= 0) break;
		}
		if (found_grp >= 0) {
			Dictionary grp = production[found_grp];
			Dictionary grp_tag = grp.get(k_tag, Dictionary());
			String tag_txt = String(tag.get(k_text, ""));
			if (String(grp_tag.get(k_text, "")).is_empty() && !tag_txt.is_empty()) {
				grp[k_tag] = tag;
				grp[k_label] = plain_call(tag_txt);
			}
			continue;
		}
		String lbl = plain_call(String(tag.get(k_text, "")));
		String iname = String(tag.get(k_icon_name, ""));
		Dictionary row;
		row[k_kind] = "tag";
		row[k_name] = iname;
		row[k_label] = !lbl.is_empty() ? lbl : call_pretty(p_pretty_fn, iname);
		row[k_at] = at;
		row[k_n] = 1;
		row[k_boxes] = PackedVector3Array();
		row[k_edges] = PackedVector2Array();
		row[k_cells] = Array();
		row[k_tag] = tag;
		tag_rows.push_back(row);
	}

	auto sort_nearest = [&](std::vector<Variant> &vec) {
		std::sort(vec.begin(), vec.end(), [&](const Variant &p_a, const Variant &p_b) {
			const Dictionary a = p_a;
			const Dictionary b = p_b;
			Vector2 pa = a[k_at];
			Vector2 pb = b[k_at];
			return pa.distance_squared_to(p_centre) < pb.distance_squared_to(p_centre);
		});
	};
	sort_nearest(production);
	sort_nearest(others);
	sort_nearest(tag_rows);
	sort_nearest(stops);

	Array results;
	auto push_all = [&](const std::vector<Variant> &vec) {
		for (const Variant &d : vec) {
			results.append(d);
		}
	};
	push_all(production);
	push_all(others);
	push_all(tag_rows);
	push_all(stops);

	int selected = -1;
	if (!p_picked.is_empty()) {
		Variant pk = p_picked.get(k_kind, Variant());
		Variant pa = p_picked.get(k_at, Variant());
		for (int64_t i = 0; i < results.size(); ++i) {
			Dictionary r = results[i];
			if (r[k_kind] == pk && r[k_at] == pa) {
				selected = (int)i;
				break;
			}
		}
	}

	Dictionary out;
	out["results"] = results;
	out["selected"] = selected;
	return out;
}

// ============================================================================
// ui_skins.gd
// ============================================================================

String UiCoreNative::ui_skin_resolve(const String &p_setting_value, const String &p_look_id,
		const String &p_look_skin, const String &p_cli, const Dictionary &p_known_skins) const {
	auto has_skin = [&](const String &k) {
		return k == "auto" || k == "factorio" || p_known_skins.has(k);
	};
	String cli = p_cli.strip_edges().to_lower();
	if (!cli.is_empty() && cli != "auto" && has_skin(cli)) {
		return cli;
	}
	String picked = (cli == "auto") ? cli : p_setting_value.strip_edges().to_lower();
	if (picked.is_empty() || picked == "auto") {
		String target = p_look_skin.strip_edges().to_lower();
		if (!target.is_empty() && has_skin(target) && target != "auto") {
			return target;
		}
		String lid = p_look_id.to_lower();
		if (lid.contains("cozy")) return "cozy";
		if (lid.contains("cell-shaded")) return "cell-shaded";
		if (lid.contains("grim")) return "grim-industrial";
		return "factorio";
	}
	return has_skin(picked) ? picked : String("factorio");
}

static void write_rgba8(uint8_t *p_dst, const Color &p_c) {
	p_dst[0] = (uint8_t)std::clamp<int>((int)std::lround((double)p_c.r * 255.0), 0, 255);
	p_dst[1] = (uint8_t)std::clamp<int>((int)std::lround((double)p_c.g * 255.0), 0, 255);
	p_dst[2] = (uint8_t)std::clamp<int>((int)std::lround((double)p_c.b * 255.0), 0, 255);
	p_dst[3] = (uint8_t)std::clamp<int>((int)std::lround((double)p_c.a * 255.0), 0, 255);
}

static void fill_rounded_rect_buf(uint8_t *p_buf, int p_w, int p_h, int p_r, int p_bw,
		const Color &p_fill, const Color &p_border) {
	double r_lim = (double)p_r + 0.5;
	double inner_lim = std::max<double>(0.0, (double)(p_r - p_bw)) + 0.25;
	for (int y = 0; y < p_h; ++y) {
		double dy = std::max<double>(0.0, std::max<double>((double)(p_r - y), (double)(y - (p_h - 1 - p_r))));
		for (int x = 0; x < p_w; ++x) {
			double dx = std::max<double>(0.0, std::max<double>((double)(p_r - x), (double)(x - (p_w - 1 - p_r))));
			double dist = std::sqrt(dx * dx + dy * dy);
			if (dist > r_lim) {
				continue;
			}
			bool inside = (x >= p_bw && x < p_w - p_bw && y >= p_bw && y < p_h - p_bw && dist <= inner_lim);
			write_rgba8(p_buf + ((int64_t)y * p_w + x) * 4, inside ? p_fill : p_border);
		}
	}
}

PackedByteArray UiCoreNative::ui_skin_rounded_rect_rgba8(int p_w, int p_h, int p_r, int p_bw,
		Color p_fill, Color p_border) const {
	PackedByteArray out;
	if (p_w <= 0 || p_h <= 0 || p_w > 4096 || p_h > 4096) {
		return out;
	}
	int64_t bytes = (int64_t)p_w * p_h * 4;
	out.resize(bytes);
	std::memset(out.ptrw(), 0, (size_t)bytes);
	fill_rounded_rect_buf(out.ptrw(), p_w, p_h, p_r, p_bw, p_fill, p_border);
	return out;
}

PackedByteArray UiCoreNative::ui_skin_checkbox_rgba8(int p_size, int p_r, int p_bw, Color p_fill, Color p_border,
		bool p_checked, Color p_tick_color) const {
	PackedByteArray out = ui_skin_rounded_rect_rgba8(p_size, p_size, p_r, p_bw, p_fill, p_border);
	if (out.is_empty() || !p_checked) {
		return out;
	}
	uint8_t *buf = out.ptrw();
	double s = (double)p_size;
	double ax = s * 0.24, ay = s * 0.54;
	double bx = s * 0.44, by = s * 0.74;
	double cx = s * 0.77, cy = s * 0.30;
	double thick = std::max<double>(1.3, s * 0.12);
	for (int y = 0; y < p_size; ++y) {
		for (int x = 0; x < p_size; ++x) {
			double d = std::min(seg_dist_2d((double)x, (double)y, ax, ay, bx, by),
					seg_dist_2d((double)x, (double)y, bx, by, cx, cy));
			if (d <= thick) {
				write_rgba8(buf + ((int64_t)y * p_size + x) * 4, p_tick_color);
			}
		}
	}
	return out;
}

PackedByteArray UiCoreNative::ui_skin_bevel_rgba8(int p_w, int p_h, int p_bw, Color p_bg, Color p_hi,
		Color p_lo, Color p_border) const {
	PackedByteArray out;
	if (p_w <= 0 || p_h <= 0 || p_w > 4096 || p_h > 4096) {
		return out;
	}
	int64_t bytes = (int64_t)p_w * p_h * 4;
	out.resize(bytes);
	uint8_t *buf = out.ptrw();
	int bw = std::max(0, p_bw);
	for (int y = 0; y < p_h; ++y) {
		for (int x = 0; x < p_w; ++x) {
			Color c = p_bg;
			if (x == 0 || y == 0 || x == p_w - 1 || y == p_h - 1) {
				c = p_border;
			} else if (x <= bw || y <= bw) {
				c = p_hi;
			} else if (x >= p_w - 1 - bw || y >= p_h - 1 - bw) {
				c = p_lo;
			}
			write_rgba8(buf + ((int64_t)y * p_w + x) * 4, c);
		}
	}
	return out;
}

// ============================================================================
// ui_sounds.gd
// ============================================================================

Dictionary UiCoreNative::ui_sounds_parse_lua(const String &p_text) const {
	Dictionary out;
	CharString utf8 = p_text.utf8();
	std::string cleaned = lua_without_comments(std::string(utf8.get_data(), (size_t)utf8.length()));
	size_t at = cleaned.find("\"gui-style\"");
	if (at == std::string::npos) {
		return out;
	}
	LuaBraces lt(cleaned);
	int open = lt.enclosing(at);
	if (open < 0) {
		return out;
	}
	for (const auto &child : lt.children(open)) {
		if (child.second.empty()) {
			continue;
		}
		int s_open = child.first;
		std::string own = lt.top_level(s_open);
		std::vector<std::pair<int, std::string>> subs = lt.children(s_open);

		Dictionary entry;
		entry[k_type] = String::utf8(lua_str_value(own, "type").c_str());
		entry[k_parent] = String::utf8(lua_str_value(own, "parent").c_str());

		Dictionary click;
		bool has_click = lua_sound_value(lt, own, subs, "left_click_sound", click, k_path, k_volume);
		if (!has_click) {
			has_click = lua_nested_sound(lt, subs, "left_click_sound", click, k_path, k_volume);
		}
		if (has_click) {
			entry[k_click] = click;
		}
		Dictionary opened;
		if (lua_sound_value(lt, own, subs, "opened_sound", opened, k_path, k_volume)) {
			entry[k_opened] = opened;
		}
		out[String::utf8(child.second.c_str())] = entry;
	}
	return out;
}

// ============================================================================
// research_window.gd
// ============================================================================

PackedStringArray UiCoreNative::research_sorted_techs(const Dictionary &p_techs) const {
	Array keys = p_techs.keys();
	std::vector<String> names;
	names.reserve(keys.size());
	for (int64_t i = 0; i < keys.size(); ++i) {
		names.push_back(String(keys[i]));
	}
	std::sort(names.begin(), names.end(), [&](const String &a, const String &b) {
		return tech_order_less(p_techs, a, b) < 0;
	});
	PackedStringArray out;
	out.resize((int64_t)names.size());
	for (int64_t i = 0; i < (int64_t)names.size(); ++i) {
		out[i] = names[i];
	}
	return out;
}

PackedStringArray UiCoreNative::research_list_order(const Dictionary &p_techs, const PackedStringArray &p_sorted,
		bool p_essential_only, const String &p_selected) const {
	PackedStringArray s1, s0, s2;
	for (int64_t i = 0; i < p_sorted.size(); ++i) {
		const String &t = p_sorted[i];
		Variant iv = p_techs.get(t, Variant());
		if (iv.get_type() != Variant::DICTIONARY) continue;
		Dictionary info = iv;
		bool shown = !p_essential_only || bool(info.get(k_essential, true)) || t == p_selected;
		if (!shown) continue;
		int st = (int)info.get(k_state, 0);
		if (st == 1) s1.append(t);
		else if (st == 0) s0.append(t);
		else if (st == 2) s2.append(t);
	}
	s1.append_array(s0);
	s1.append_array(s2);
	return s1;
}

PackedStringArray UiCoreNative::research_missing_prerequisites(const Dictionary &p_techs, const String &p_tech,
		const PackedStringArray &p_queued) const {
	std::unordered_set<std::string> have;
	for (int64_t i = 0; i < p_queued.size(); ++i) {
		have.insert(p_queued[i].utf8().get_data());
	}
	std::unordered_set<std::string> visiting;
	PackedStringArray out;
	add_missing_dfs(p_techs, p_tech, have, visiting, out);
	return out;
}

Dictionary UiCoreNative::research_chain_blocked_map(const Dictionary &p_techs) const {
	std::unordered_map<std::string, int> memo;
	Array keys = p_techs.keys();
	Dictionary out;
	for (int64_t i = 0; i < keys.size(); ++i) {
		String t = String(keys[i]);
		out[t] = chain_blocked_dfs(p_techs, t, memo);
	}
	return out;
}

int UiCoreNative::research_slot_state(const Dictionary &p_techs, const String &p_tech, bool p_research_chain,
		bool p_orange_factorio, const PackedStringArray &p_queued, const Dictionary &p_blocked_cache) const {
	Variant iv = p_techs.get(p_tech, Variant());
	if (iv.get_type() != Variant::DICTIONARY) {
		return 1;
	}
	Dictionary info = iv;
	int state = (int)info.get(k_state, 1);
	if (state != 0 || !p_research_chain || !String(info.get(k_trigger, "")).is_empty()) {
		return state;
	}
	if (p_orange_factorio) {
		std::unordered_set<std::string> qset;
		for (int64_t i = 0; i < p_queued.size(); ++i) {
			qset.insert(p_queued[i].utf8().get_data());
		}
		Variant pv = info.get(k_prerequisites, Array());
		if (pv.get_type() == Variant::ARRAY) {
			Array pres = pv;
			for (int64_t i = 0; i < pres.size(); ++i) {
				String ps = String(pres[i]);
				Variant pre_v = p_techs.get(ps, Variant());
				if (pre_v.get_type() == Variant::DICTIONARY) {
					Dictionary pre = pre_v;
					if ((int)pre.get(k_state, 0) != 2 && !qset.count(ps.utf8().get_data())) {
						return 0;
					}
				}
			}
		}
		return 3; // TechSlot.CONDITIONAL
	}
	if (p_blocked_cache.has(p_tech)) {
		return bool(p_blocked_cache[p_tech]) ? 0 : 3;
	}
	std::unordered_map<std::string, int> memo;
	return chain_blocked_dfs(p_techs, p_tech, memo) ? 0 : 3;
}

PackedStringArray UiCoreNative::research_required_by(const Dictionary &p_techs, const PackedStringArray &p_sorted,
		const String &p_tech) const {
	PackedStringArray out;
	for (int64_t i = 0; i < p_sorted.size(); ++i) {
		const String &other = p_sorted[i];
		Variant iv = p_techs.get(other, Variant());
		if (iv.get_type() != Variant::DICTIONARY) continue;
		Dictionary info = iv;
		Variant pv = info.get(k_prerequisites, Array());
		if (pv.get_type() == Variant::ARRAY) {
			Array pres = pv;
			for (int64_t j = 0; j < pres.size(); ++j) {
				if (String(pres[j]) == p_tech) {
					out.append(other);
					break;
				}
			}
		}
	}
	return out;
}

bool UiCoreNative::research_matches(const Dictionary &p_techs, const String &p_tech, const String &p_query,
		const String &p_title, const Callable &p_recipe_fn) const {
	if (p_title.to_lower().contains(p_query) || p_tech.contains(p_query)) {
		return true;
	}
	Variant iv = p_techs.get(p_tech, Variant());
	if (iv.get_type() != Variant::DICTIONARY) {
		return false;
	}
	Dictionary info = iv;
	Variant ev = info.get(k_effects, Array());
	if (ev.get_type() == Variant::ARRAY) {
		Array effects = ev;
		for (int64_t i = 0; i < effects.size(); ++i) {
			if (effects[i].get_type() == Variant::ARRAY) {
				Array e = effects[i];
				if (e.size() >= 2 && String(e[0]) == "unlock-recipe") {
					String rname = call_pretty(p_recipe_fn, String(e[1]));
					if (rname.to_lower().contains(p_query)) {
						return true;
					}
				}
			}
		}
	}
	return false;
}

Dictionary UiCoreNative::research_build_tree_layout(const Dictionary &p_techs, const PackedStringArray &p_sorted,
		const String &p_selected, bool p_essential_only, Vector2 p_cell, Vector2 p_big,
		Vector2 p_gap, Vector2 p_margin, Vector2 p_view, double p_scale) const {
	Dictionary result;
	if (p_techs.is_empty() || p_selected.is_empty() || !p_techs.has(p_selected)) {
		result["empty"] = true;
		return result;
	}
	result["empty"] = false;

	auto is_shown = [&](const String &t) -> bool {
		if (!p_essential_only || t == p_selected) return true;
		Variant iv = p_techs.get(t, Variant());
		if (iv.get_type() != Variant::DICTIONARY) return false;
		return bool(Dictionary(iv).get(k_essential, true));
	};

	std::unordered_map<std::string, int> up;
	std::vector<String> todo;
	up[p_selected.utf8().get_data()] = 0;
	todo.push_back(p_selected);
	size_t head = 0;
	while (head < todo.size()) {
		String t = todo[head++];
		int cur_d = up[t.utf8().get_data()];
		if (cur_d > (int)p_techs.size()) {
			continue; // cycle safety
		}
		Dictionary td = p_techs[t];
		Variant pv = td.get(k_prerequisites, Array());
		if (pv.get_type() != Variant::ARRAY) continue;
		Array pres = pv;
		for (int64_t i = 0; i < pres.size(); ++i) {
			String pn = String(pres[i]);
			if (!p_techs.has(pn) || !is_shown(pn)) continue;
			std::string pk = pn.utf8().get_data();
			int d = cur_d + 1;
			auto it = up.find(pk);
			if (it == up.end() || it->second < d) {
				up[pk] = d;
				todo.push_back(pn);
			}
		}
	}

	std::unordered_map<int, std::vector<String>> rows;
	for (const auto &kv : up) {
		rows[-kv.second].push_back(String::utf8(kv.first.c_str()));
	}
	// Deterministic initial order before barycenter sort
	for (auto &kv : rows) {
		std::sort(kv.second.begin(), kv.second.end(), [&](const String &a, const String &b) {
			return tech_order_less(p_techs, a, b) < 0;
		});
	}
	PackedStringArray req_by = research_required_by(p_techs, p_sorted, p_selected);
	std::vector<String> below;
	for (int64_t i = 0; i < req_by.size(); ++i) {
		const String &t = req_by[i];
		if (is_shown(t) && !up.count(t.utf8().get_data())) {
			below.push_back(t);
		}
	}
	if (!below.empty()) {
		rows[1] = below;
	}

	std::vector<int> row_keys;
	row_keys.reserve(rows.size());
	for (const auto &kv : rows) {
		row_keys.push_back(kv.first);
	}
	std::sort(row_keys.begin(), row_keys.end());

	std::unordered_map<std::string, double> x_of;
	x_of[p_selected.utf8().get_data()] = 0.0;
	for (int r = -1; r >= row_keys.front(); --r) {
		auto rit = rows.find(r);
		if (rit == rows.end()) continue;
		std::vector<String> &list = rit->second;
		std::unordered_map<std::string, double> mean;
		for (const String &t : list) {
			double sum = 0.0;
			int cnt = 0;
			for (const auto &xkv : x_of) {
				String other = String::utf8(xkv.first.c_str());
				Dictionary od = p_techs[other];
				Array opres = od.get(k_prerequisites, Array());
				bool has_t = false;
				for (int64_t i = 0; i < opres.size(); ++i) {
					if (String(opres[i]) == t) {
						has_t = true;
						break;
					}
				}
				if (has_t) {
					sum += xkv.second;
					cnt += 1;
				}
			}
			mean[t.utf8().get_data()] = cnt == 0 ? 0.0 : (sum / (double)cnt);
		}
		std::sort(list.begin(), list.end(), [&](const String &a, const String &b) {
			double ma = mean[a.utf8().get_data()];
			double mb = mean[b.utf8().get_data()];
			if (ma != mb) return ma < mb;
			String oa = String(Dictionary(p_techs[a]).get(k_order, ""));
			String ob = String(Dictionary(p_techs[b]).get(k_order, ""));
			return oa < ob;
		});
		for (size_t i = 0; i < list.size(); ++i) {
			x_of[list[i].utf8().get_data()] = (double)i - (double)(list.size() - 1) * 0.5;
		}
	}

	int widest = 1;
	for (int r : row_keys) {
		widest = std::max(widest, (int)rows[r].size());
	}
	float width = std::max(p_margin.x * 2.0f + (float)widest * (p_cell.x + p_gap.x) + p_big.x, p_view.x);

	Dictionary pos;
	std::unordered_map<std::string, Rect2> pos_map;
	std::unordered_map<std::string, int> row_of;
	std::unordered_map<int, std::pair<float, float>> row_span;
	Array placed;

	float y = p_margin.y;
	for (int r : row_keys) {
		const std::vector<String> &list = rows[r];
		float h = (r == 0) ? p_big.y : p_cell.y;
		float row_w = 0.0f;
		for (const String &t : list) {
			row_w += (t == p_selected ? p_big.x : p_cell.x) + p_gap.x;
		}
		row_w -= p_gap.x;
		float x = (width - row_w) * 0.5f;
		for (const String &t : list) {
			Vector2 sz = (t == p_selected) ? p_big : p_cell;
			Vector2 at(x, y + (h - sz.y) * 0.5f);
			Rect2 rect(at, sz);
			pos[t] = rect;
			std::string tk = t.utf8().get_data();
			pos_map[tk] = rect;
			row_of[tk] = r;
			Dictionary item;
			item[k_t] = t;
			item["rect"] = rect;
			item["big"] = (t == p_selected);
			placed.append(item);
			x += sz.x + p_gap.x;
		}
		row_span[r] = std::make_pair(y, y + h);
		y += h + p_gap.y;
	}

	// Route orthogonal edges
	struct Edge {
		String from;
		String to;
		int idx = 0;
	};
	std::vector<Edge> edges;
	Array pos_keys = pos.keys();
	for (int64_t i = 0; i < pos_keys.size(); ++i) {
		String t = String(pos_keys[i]);
		int rt = row_of[t.utf8().get_data()];
		Dictionary td = p_techs[t];
		Array pres = td.get(k_prerequisites, Array());
		for (int64_t j = 0; j < pres.size(); ++j) {
			String p = String(pres[j]);
			auto pit = row_of.find(p.utf8().get_data());
			if (pit != row_of.end() && pit->second < rt) {
				Edge e;
				e.from = p;
				e.to = t;
				e.idx = (int)edges.size();
				edges.push_back(e);
			}
		}
	}

	std::unordered_map<std::string, std::vector<int>> outs;
	std::unordered_map<std::string, std::vector<int>> ins;
	for (const Edge &e : edges) {
		outs[e.from.utf8().get_data()].push_back(e.idx);
		ins[e.to.utf8().get_data()].push_back(e.idx);
	}

	float px16 = (float)std::round(16.0 * p_scale);
	float px12 = (float)std::round(12.0 * p_scale);
	float px1 = (float)std::round(1.0 * p_scale);
	float px_lane = (float)std::round(4.0 * p_scale);
	float step = (float)std::max(2, (int)std::round(4.0 * p_scale));

	auto spread = [&](const Rect2 &rect, int i, int n) -> float {
		if (n <= 1) return std::round(rect.get_center().x);
		float room = std::min(rect.size.x - px16, px12 * (float)(n - 1));
		return std::round(rect.get_center().x - room * 0.5f + room * (float)i / (float)(n - 1));
	};

	std::vector<float> exit_x(edges.size(), 0.0f);
	std::vector<float> entry_x(edges.size(), 0.0f);
	for (auto &kv : outs) {
		auto &vec = kv.second;
		std::sort(vec.begin(), vec.end(), [&](int a, int b) {
			return pos_map[edges[a].to.utf8().get_data()].get_center().x < pos_map[edges[b].to.utf8().get_data()].get_center().x;
		});
		const Rect2 &rect = pos_map[kv.first];
		for (int i = 0; i < (int)vec.size(); ++i) {
			exit_x[vec[i]] = spread(rect, i, (int)vec.size());
		}
	}
	for (auto &kv : ins) {
		auto &vec = kv.second;
		std::sort(vec.begin(), vec.end(), [&](int a, int b) {
			return pos_map[edges[a].from.utf8().get_data()].get_center().x < pos_map[edges[b].from.utf8().get_data()].get_center().x;
		});
		const Rect2 &rect = pos_map[kv.first];
		for (int i = 0; i < (int)vec.size(); ++i) {
			entry_x[vec[i]] = spread(rect, i, (int)vec.size());
		}
	}

	std::unordered_map<int, int> lane_count;
	auto get_lane = [&](int r) -> float {
		float top = row_span.count(r - 1) ? row_span[r - 1].second : (row_span[r].first - p_gap.y);
		float bottom = row_span[r].first;
		int room = std::max(1, (int)((bottom - top - px_lane * 2.0f) / std::max(1.0f, px_lane)) + 1);
		int k = lane_count[r];
		lane_count[r] = k + 1;
		return std::round(top + px_lane + px_lane * (float)(k % room)) + 0.5f;
	};

	struct UsedChan {
		float x;
		int ra;
		int rb;
	};
	std::vector<UsedChan> used_channels;
	Array lines;

	for (const Edge &e : edges) {
		const Rect2 &a = pos_map[e.from.utf8().get_data()];
		const Rect2 &b = pos_map[e.to.utf8().get_data()];
		int ra = row_of[e.from.utf8().get_data()];
		int rb = row_of[e.to.utf8().get_data()];
		float x0 = exit_x[e.idx] + 0.5f;
		float x1 = entry_x[e.idx] + 0.5f;
		PackedVector2Array pts;
		pts.append(Vector2(x0, a.position.y + a.size.y));
		if (rb == ra + 1) {
			float ly = get_lane(rb);
			pts.append(Vector2(x0, ly));
			pts.append(Vector2(x1, ly));
			pts.append(Vector2(x1, b.position.y));
		} else {
			float y1 = get_lane(ra + 1);
			float y2 = get_lane(rb);
			float channel = x1;
			for (int k = 0; k < 400; ++k) {
				float sign = (k % 2 == 1) ? 1.0f : -1.0f;
				float x = x1 + std::ceil((float)k * 0.5f) * step * sign;
				bool free_x = true;
				for (const auto &pkv : pos_map) {
					int r = row_of[pkv.first];
					if (r > ra && r < rb) {
						Rect2 grown = pkv.second.grow(px1);
						if (grown.has_point(Vector2(x, pkv.second.get_center().y))) {
							free_x = false;
							break;
						}
					}
				}
				if (free_x) {
					for (const UsedChan &u : used_channels) {
						if (std::abs(u.x - x) < step * 0.5f && !(u.rb <= ra || u.ra >= rb)) {
							free_x = false;
							break;
						}
					}
				}
				if (free_x) {
					channel = std::round(x) + 0.5f;
					break;
				}
			}
			used_channels.push_back({ channel, ra, rb });
			pts.append(Vector2(x0, y1));
			pts.append(Vector2(channel, y1));
			pts.append(Vector2(channel, y2));
			pts.append(Vector2(x1, y2));
			pts.append(Vector2(x1, b.position.y));
		}
		lines.append(pts);
	}

	result["placed"] = placed;
	result["lines"] = lines;
	result["min_size"] = Vector2(width, std::max(y + p_margin.y - p_gap.y, p_view.y));
	return result;
}

// ============================================================================
// ui_model.gd
// ============================================================================

Array UiCoreNative::ui_slot_dicts(const Array &p_slots, int p_min_size) const {
	int64_t n = p_slots.size();
	int64_t total = std::max<int64_t>(n, (int64_t)std::max(0, p_min_size));
	Array out;
	out.resize(total);
	for (int64_t i = 0; i < n; ++i) {
		if (p_slots[i].get_type() == Variant::ARRAY) {
			Array entry = p_slots[i];
			if (entry.size() >= 2 && !String(entry[0]).is_empty() && (int64_t)entry[1] > 0) {
				Dictionary d;
				d[k_item] = String(entry[0]);
				d[k_count] = (int64_t)entry[1];
				if (entry.size() >= 3) {
					d[k_quality] = String(entry[2]);
				}
				if (entry.size() >= 4 && (int64_t)entry[3] >= 0) {
					d[k_freshness] = (double)(int64_t)entry[3] / 1000.0;
				}
				if (entry.size() >= 5) {
					d[k_durability] = (double)(int64_t)entry[4] / 1000.0;
				}
				out[i] = d;
				continue;
			}
		}
		out[i] = Dictionary();
	}
	for (int64_t i = n; i < total; ++i) {
		out[i] = Dictionary();
	}
	return out;
}

Dictionary UiCoreNative::ui_diff_slots(const Array &p_prev_slots, const PackedInt32Array &p_prev_highlights,
		const Array &p_new_slots, bool p_track_highlights, int64_t p_now_ms) const {
	int64_t new_n = p_new_slots.size();
	PackedInt32Array next_highlights;
	next_highlights.resize(new_n);
	int32_t *nh_ptr = next_highlights.ptrw();

	if (p_track_highlights) {
		std::unordered_map<std::string, int64_t> before_totals;
		std::unordered_map<std::string, int32_t> old_active;
		int64_t prev_n = p_prev_slots.size();
		int64_t ph_n = p_prev_highlights.size();
		const int32_t *ph_ptr = p_prev_highlights.ptr();

		for (int64_t i = 0; i < prev_n; ++i) {
			if (p_prev_slots[i].get_type() != Variant::DICTIONARY) continue;
			Dictionary old_d = p_prev_slots[i];
			if (old_d.is_empty()) continue;
			std::string key = slot_item_key(old_d, k_item, k_quality).utf8().get_data();
			before_totals[key] += (int64_t)old_d.get(k_count, 0);
			if (i < ph_n && ph_ptr[i] > (int32_t)p_now_ms) {
				auto it = old_active.find(key);
				if (it == old_active.end() || ph_ptr[i] > it->second) {
					old_active[key] = ph_ptr[i];
				}
			}
		}

		std::unordered_map<std::string, int64_t> after_totals;
		std::vector<std::string> slot_keys(new_n);
		for (int64_t i = 0; i < new_n; ++i) {
			if (p_new_slots[i].get_type() != Variant::DICTIONARY) continue;
			Dictionary d = p_new_slots[i];
			if (d.is_empty()) continue;
			std::string key = slot_item_key(d, k_item, k_quality).utf8().get_data();
			slot_keys[i] = key;
			after_totals[key] += (int64_t)d.get(k_count, 0);
		}

		int32_t expire = (int32_t)(p_now_ms + 1000);
		for (int64_t i = 0; i < new_n; ++i) {
			if (slot_keys[i].empty()) {
				nh_ptr[i] = 0;
				continue;
			}
			Dictionary d = p_new_slots[i];
			const std::string &key = slot_keys[i];
			bool increased = after_totals[key] > before_totals[key];
			bool same_pos = false;
			int64_t old_c = 0;
			if (i < prev_n && p_prev_slots[i].get_type() == Variant::DICTIONARY) {
				Dictionary od = p_prev_slots[i];
				if (!od.is_empty() && slot_item_key(od, k_item, k_quality).utf8().get_data() == key) {
					same_pos = true;
					old_c = (int64_t)od.get(k_count, 0);
				}
			}
			int64_t new_c = (int64_t)d.get(k_count, 0);
			int32_t old_exp = (same_pos && i < ph_n && ph_ptr[i] > (int32_t)p_now_ms) ? ph_ptr[i] : 0;
			if (increased) {
				nh_ptr[i] = (!same_pos || new_c > old_c) ? expire : old_exp;
			} else if (same_pos && new_c == old_c) {
				nh_ptr[i] = old_exp;
			} else {
				auto it = old_active.find(key);
				nh_ptr[i] = (it != old_active.end()) ? it->second : 0;
			}
		}
	} else if (new_n > 0) {
		std::memset(nh_ptr, 0, (size_t)new_n * sizeof(int32_t));
	}

	Dictionary counts;
	for (int64_t i = 0; i < new_n; ++i) {
		if (p_new_slots[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary d = p_new_slots[i];
		if (!d.is_empty()) {
			Variant it = d[k_item];
			counts[it] = (int64_t)counts.get(it, 0) + (int64_t)d[k_count];
		}
	}

	Dictionary out;
	out["highlights"] = next_highlights;
	out["counts"] = counts;
	return out;
}

int UiCoreNative::ui_refill_slot(const Array &p_slots, const String &p_item, const String &p_quality) const {
	return refill_slot_impl(p_slots, p_item, p_quality, k_item, k_count, k_quality);
}

String UiCoreNative::ui_built_quality(const Array &p_slots, const String &p_item, const String &p_wanted) const {
	return built_quality_impl(p_slots, p_item, p_wanted, k_item, k_count, k_quality);
}

Array UiCoreNative::ui_spend_from_slots(const Array &p_main_slots, const Dictionary &p_spent,
		int p_spent_hand, const String &p_spent_held, const String &p_spent_quality) const {
	Array out = p_main_slots.duplicate();
	int hand = p_spent_hand;
	if (hand > out.size() || (hand > 0 && String(Dictionary(out[hand - 1]).get(k_item, "")) != p_spent_held)) {
		hand = p_spent_hand > 0 ? refill_slot_impl(out, p_spent_held, p_spent_quality, k_item, k_count, k_quality) : 0;
	}
	Array keys = p_spent.keys();
	for (int64_t i = 0; i < keys.size(); ++i) {
		String name = String(keys[i]);
		bool mine = (name == p_spent_held && p_spent_hand > 0);
		int64_t left = (int64_t)p_spent[keys[i]];
		while (left > 0) {
			String q = built_quality_impl(out, name, mine ? p_spent_quality : String("normal"), k_item, k_count, k_quality);
			int at = refill_slot_impl(out, name, q, k_item, k_count, k_quality);
			if (mine && hand > 0 && String(Dictionary(out[hand - 1]).get(k_quality, "normal")) == q) {
				at = hand;
			}
			if (at == 0) {
				break;
			}
			Dictionary st = Dictionary(out[at - 1]).duplicate();
			int64_t cur_c = (int64_t)st.get(k_count, 0);
			int64_t k = std::min(left, cur_c);
			if (k <= 0) {
				break;
			}
			int64_t rem = cur_c - k;
			st[k_count] = rem;
			left -= k;
			out[at - 1] = rem > 0 ? Variant(st) : Variant(Dictionary());
			if (mine && at == hand && rem <= 0) {
				hand = refill_slot_impl(out, name, p_spent_quality, k_item, k_count, k_quality);
			}
		}
	}
	Array res;
	res.append(out);
	res.append(hand);
	res.append(p_spent_hand);
	res.append(p_spent_held);
	res.append(p_spent_quality);
	return res;
}

void UiCoreNative::ui_update_craftable(Array p_recipes, const Dictionary &p_counts) const {
	constexpr int64_t NO_LIMIT = (int64_t)1 << 30;
	std::unordered_map<std::string, int64_t> cmap;
	Array ckeys = p_counts.keys();
	cmap.reserve(ckeys.size());
	for (int64_t i = 0; i < ckeys.size(); ++i) {
		cmap[String(ckeys[i]).utf8().get_data()] = (int64_t)p_counts[ckeys[i]];
	}
	for (int64_t i = 0; i < p_recipes.size(); ++i) {
		if (p_recipes[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary r = p_recipes[i];
		if (!bool(r.get(k_hand, true))) {
			r[k_craftable] = 0;
			continue;
		}
		int64_t sc = (int64_t)r.get(k_server_craftable, -1);
		Variant iv = r.get(k_ingredients, Array());
		Array ings = iv.get_type() == Variant::ARRAY ? Array(iv) : Array();
		if (sc >= 0 || ings.is_empty()) {
			r[k_craftable] = sc;
			continue;
		}
		int64_t n = NO_LIMIT;
		for (int64_t j = 0; j < ings.size(); ++j) {
			if (ings[j].get_type() != Variant::ARRAY) continue;
			Array ing = ings[j];
			if (ing.size() >= 2 && (int64_t)ing[1] > 0) {
				int64_t need = (int64_t)ing[1];
				auto it = cmap.find(String(ing[0]).utf8().get_data());
				int64_t have = (it != cmap.end()) ? it->second : 0;
				n = std::min(n, have / need);
			}
		}
		r[k_craftable] = (n != NO_LIMIT) ? n : -1;
	}
}

int UiCoreNative::ui_craftable_now(const Dictionary &p_r, int p_n, const Array &p_pending_crafts,
		const Array &p_recipes, const Dictionary &p_counts) const {
	std::unordered_map<std::string, Array> r_ings;
	for (int64_t i = 0; i < p_recipes.size(); ++i) {
		if (p_recipes[i].get_type() == Variant::DICTIONARY) {
			Dictionary d = p_recipes[i];
			r_ings[String(d.get(k_name, "")).utf8().get_data()] = d.get(k_ingredients, Array());
		}
	}
	std::unordered_map<std::string, double> taken;
	for (int64_t i = 0; i < p_pending_crafts.size(); ++i) {
		if (p_pending_crafts[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary p = p_pending_crafts[i];
		auto it = r_ings.find(String(p.get(k_recipe, "")).utf8().get_data());
		if (it == r_ings.end()) continue;
		double cnt = (double)(int64_t)p.get(k_count, 0);
		for (int64_t j = 0; j < it->second.size(); ++j) {
			if (it->second[j].get_type() != Variant::ARRAY) continue;
			Array ing = it->second[j];
			if (ing.size() >= 2) {
				taken[String(ing[0]).utf8().get_data()] += (double)ing[1] * cnt;
			}
		}
	}
	int can = p_n;
	Array ings = p_r.get(k_ingredients, Array());
	for (int64_t i = 0; i < ings.size(); ++i) {
		if (ings[i].get_type() != Variant::ARRAY) continue;
		Array ing = ings[i];
		if (ing.size() >= 2 && (double)ing[1] > 0.0) {
			String item = String(ing[0]);
			double have = (double)(int64_t)p_counts.get(item, 0);
			auto tit = taken.find(item.utf8().get_data());
			double used = (tit != taken.end()) ? tit->second : 0.0;
			int max_c = (int)std::floor((have - used) / (double)ing[1]);
			can = std::min(can, max_c);
		}
	}
	return can;
}

Dictionary UiCoreNative::ui_total_raw(const String &p_name, const Array &p_recipes,
		const Dictionary &p_given, int p_max_depth) const {
	Dictionary out;
	double time = 0.0;
	Dictionary items;
	bool expanded = false;
	bool too_complex = false;

	std::unordered_map<std::string, RawMaker> makers;
	std::unordered_map<std::string, Dictionary> by_name;
	build_makers_map(p_recipes, makers, by_name, k_name, k_hand, k_products, k_ingredients, k_energy);

	Dictionary r;
	auto it = by_name.find(p_name.utf8().get_data());
	if (it != by_name.end()) {
		r = it->second;
	}
	if (r.is_empty() || Array(r.get(k_ingredients, Array())).is_empty()) {
		r = p_given;
	}
	bool valid = !r.is_empty() && r.get(k_ingredients, Variant()).get_type() == Variant::ARRAY &&
			!Array(r[k_ingredients]).is_empty();
	if (valid) {
		std::vector<std::string> path;
		path.push_back(p_name.utf8().get_data());
		add_raw_rec(r, 1.0, makers, time, items, expanded, too_complex, path, p_max_depth, k_energy, k_ingredients);
	}
	out["time"] = time;
	out["items"] = items;
	out["expanded"] = expanded;
	out["too_complex"] = too_complex;
	out["_valid"] = valid;
	return out;
}

Dictionary UiCoreNative::ui_short_ingredients(const Dictionary &p_r, const Array &p_recipes,
		const Dictionary &p_counts, int p_max_depth) const {
	std::unordered_map<std::string, RawMaker> makers;
	std::unordered_map<std::string, Dictionary> by_name;
	build_makers_map(p_recipes, makers, by_name, k_name, k_hand, k_products, k_ingredients, k_energy);

	std::unordered_map<std::string, double> pool;
	Array ckeys = p_counts.keys();
	for (int64_t i = 0; i < ckeys.size(); ++i) {
		pool[String(ckeys[i]).utf8().get_data()] = (double)p_counts[ckeys[i]];
	}
	Dictionary out;
	std::vector<std::string> path;
	path.push_back(String(p_r.get(k_name, "")).utf8().get_data());
	Variant iv = p_r.get(k_ingredients, Array());
	if (iv.get_type() == Variant::ARRAY) {
		Array ings = iv;
		for (int64_t i = 0; i < ings.size(); ++i) {
			if (ings[i].get_type() != Variant::ARRAY) continue;
			Array ing = ings[i];
			if (ing.size() < 2) continue;
			String item = String(ing[0]);
			std::string ikey = item.utf8().get_data();
			int64_t left = pool.count(ikey) ? (int64_t)pool[ikey] : 0;
			if (!supply_rec(item, (double)ing[1], pool, makers, path, p_max_depth)) {
				out[item] = left;
			}
		}
	}
	return out;
}

Dictionary UiCoreNative::ui_apply_recipe_details(const Array &p_rdet, const Dictionary &p_craftable,
		const Array &p_hand_categories, const Array &p_group_order) const {
	HashSet<String> hc_set;
	for (int64_t i = 0; i < p_hand_categories.size(); ++i) {
		hc_set.insert(String(p_hand_categories[i]));
	}
	bool has_hc = !hc_set.is_empty();

	auto unpack_pairs = [](const Variant &v) -> Array {
		Array out;
		if (v.get_type() != Variant::ARRAY) return out;
		Array arr = v;
		out.resize(arr.size());
		int64_t k = 0;
		for (int64_t i = 0; i < arr.size(); ++i) {
			if (arr[i].get_type() == Variant::ARRAY) {
				Array x = arr[i];
				if (x.size() >= 3) {
					Array pair;
					pair.resize(2);
					pair[0] = String(x[1]);
					pair[1] = (double)x[2];
					out[k++] = pair;
				}
			}
		}
		if (k != out.size()) {
			out.resize(k);
		}
		return out;
	};

	struct SortRec {
		int64_t gi;
		String group;
		String subgroup;
		String order;
		String name;
		Variant rec; // (a Dictionary; the sort moves them: dict_set.h)
	};

	HashMap<String, String> group_orders;
	HashSet<String> used;
	Array recipes;
	Dictionary details;
	std::vector<SortRec> sort_recs;
	sort_recs.reserve((size_t)p_rdet.size());

	for (int64_t i = 0; i < p_rdet.size(); ++i) {
		if (p_rdet[i].get_type() != Variant::ARRAY) continue;
		Array r = p_rdet[i];
		if (r.size() < 10) continue;
		String rname = String(r[0]);
		String grp = String(r[3]);
		group_orders[grp] = String(r[4]);
		used.insert(grp);
		Array cats = r[2].get_type() == Variant::ARRAY ? Array(r[2]) : Array();
		bool is_hand = true;
		if (has_hc) {
			is_hand = false;
			for (int64_t c = 0; c < cats.size(); ++c) {
				if (hc_set.has(String(cats[c]))) {
					is_hand = true;
					break;
				}
			}
		}
		int64_t cr = (int64_t)p_craftable.get(rname, 0);
		String subgrp = String(r[6]) + " " + String(r[5]);
		String ord = String(r[7]);
		Dictionary rec;
		rec[k_name] = rname;
		rec[k_group] = grp;
		rec[k_subgroup] = subgrp;
		rec[k_order] = ord;
		rec[k_group_index] = 0;
		rec[k_energy] = (double)r[1];
		rec[k_categories] = cats;
		rec[k_hand] = is_hand;
		rec[k_ingredients] = unpack_pairs(r[8]);
		Array prods = unpack_pairs(r[9]);
		if (r.size() > 10 && r[10].get_type() == Variant::ARRAY) { // their [chance, lowest, highest]
			Array fine = r[10];
			for (int64_t f = 0; f < std::min(prods.size(), fine.size()); ++f) {
				Array(prods[f]).append(fine[f]);
			}
		}
		rec[k_products] = prods;
		rec[k_server_craftable] = cr;
		rec[k_craftable] = cr;
		recipes.append(rec);
		details[rname] = rec;
		sort_recs.push_back({0, grp, subgrp, ord, rname, rec});
	}

	struct GroupOrd {
		String name;
		String order;
	};
	std::vector<GroupOrd> order;
	order.reserve(group_orders.size());
	for (const KeyValue<String, String> &kv : group_orders) {
		order.push_back({kv.key, kv.value});
	}
	std::sort(order.begin(), order.end(), [](const GroupOrd &a, const GroupOrd &b) {
		return a.order < b.order;
	});

	Array groups;
	HashMap<String, int64_t> grp_idx;
	if (!order.empty()) {
		for (const GroupOrd &g : order) {
			if (used.has(g.name) && !grp_idx.has(g.name)) {
				grp_idx[g.name] = groups.size();
				groups.append(g.name);
			}
		}
	} else {
		for (int64_t i = 0; i < p_group_order.size(); ++i) {
			String g = String(p_group_order[i]);
			if (used.has(g) && !grp_idx.has(g)) {
				grp_idx[g] = groups.size();
				groups.append(g);
			}
		}
	}
	for (const SortRec &sr : sort_recs) {
		if (!sr.group.is_empty() && !grp_idx.has(sr.group)) {
			grp_idx[sr.group] = groups.size();
			groups.append(sr.group);
		}
	}

	for (SortRec &sr : sort_recs) {
		const int64_t *found_gi = grp_idx.getptr(sr.group);
		int64_t gi = found_gi != nullptr ? *found_gi : 0;
		sr.gi = gi;
		Dictionary rec = sr.rec;
		rec[k_group_index] = gi;
	}
	if (!groups.is_empty()) {
		std::sort(sort_recs.begin(), sort_recs.end(), [](const SortRec &a, const SortRec &b) {
			if (a.gi != b.gi) return a.gi < b.gi;
			if (a.subgroup != b.subgroup) return a.subgroup < b.subgroup;
			if (a.order != b.order) return a.order < b.order;
			return a.name < b.name;
		});
		for (int64_t i = 0; i < (int64_t)sort_recs.size(); ++i) {
			recipes[i] = sort_recs[(size_t)i].rec;
		}
	}

	Array group_order_out;
	group_order_out.resize((int64_t)order.size());
	for (int64_t i = 0; i < (int64_t)order.size(); ++i) {
		group_order_out[i] = order[(size_t)i].name;
	}

	Dictionary out;
	out["recipes"] = recipes;
	out["groups"] = groups;
	out["group_order"] = group_order_out;
	out["details"] = details;
	return out;
}

PackedStringArray UiCoreNative::ui_made_in(const Array &p_categories, const Dictionary &p_category_machines,
		const Array &p_pedia_made_in) const {
	PackedStringArray out;
	std::unordered_set<std::string> seen;
	for (int64_t i = 0; i < p_categories.size(); ++i) {
		Variant mv = p_category_machines.get(String(p_categories[i]), Array());
		if (mv.get_type() != Variant::ARRAY) continue;
		Array ms = mv;
		for (int64_t j = 0; j < ms.size(); ++j) {
			String m = String(ms[j]);
			std::string mk = m.utf8().get_data();
			if (!m.is_empty() && !seen.count(mk)) {
				seen.insert(mk);
				out.append(m);
			}
		}
	}
	if (!p_category_machines.is_empty()) {
		return out;
	}
	for (int64_t i = 0; i < p_pedia_made_in.size(); ++i) {
		String m = String(p_pedia_made_in[i]);
		std::string mk = m.utf8().get_data();
		if (!m.is_empty() && !seen.count(mk)) {
			seen.insert(mk);
			out.append(m);
		}
	}
	return out;
}

Dictionary UiCoreNative::ui_parse_techs(const Array &p_list) const {
	Dictionary techs;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::ARRAY) continue;
		Array r = p_list[i];
		if (r.size() < 8) continue;
		String nm = String(r[0]);
		Dictionary t;
		t[k_order] = String(r[1]);
		t[k_prerequisites] = r[2].get_type() == Variant::ARRAY ? Array(r[2]) : Array();
		t[k_ingredients] = r[3].get_type() == Variant::ARRAY ? Array(r[3]) : Array();
		t[k_count] = (int64_t)r[4];
		t[k_seconds] = (double)r[5];
		t[k_state] = (int64_t)r[6];
		t[k_trigger] = String(r[7]);
		if (r.size() >= 14) {
			t[k_effects] = r[8].get_type() == Variant::ARRAY ? Array(r[8]) : Array();
			t[k_level] = (int64_t)r[9];
			t[k_max_level] = (int64_t)r[10];
			t[k_trigger_detail] = r[11].get_type() == Variant::ARRAY ? Array(r[11]) : Array();
			t[k_saved] = (double)(int64_t)r[12] / 1000.0;
			t[k_formula] = String(r[13]);
		} else {
			t[k_effects] = Array();
			t[k_level] = 1;
			t[k_max_level] = 1;
			t[k_trigger_detail] = Array();
			t[k_saved] = 0.0;
			t[k_formula] = String("");
		}
		t[k_essential] = r.size() >= 15 ? ((int64_t)r[14] == 1) : true;
		t[k_effects_more] = r.size() >= 16 ? (int64_t)r[15] : (int64_t)0;
		techs[nm] = t;
	}
	return techs;
}

PackedVector2Array UiCoreNative::ui_territory_borders(const Array &p_territories) const {
	PackedVector2Array out;
	for (int64_t t = 0; t < p_territories.size(); ++t) {
		if (p_territories[t].get_type() != Variant::ARRAY) continue;
		Array flat = p_territories[t];
		std::vector<Vector2i> chunks;
		std::unordered_set<int64_t> mine;
		chunks.reserve(flat.size() / 2);
		for (int64_t i = 0; i + 1 < flat.size(); i += 2) {
			int32_t cx = (int32_t)(int64_t)flat[i];
			int32_t cy = (int32_t)(int64_t)flat[i + 1];
			chunks.emplace_back(cx, cy);
			mine.insert(key_2i(cx, cy));
		}
		for (const Vector2i &c : chunks) {
			float fx = (float)c.x;
			float fy = (float)c.y;
			if (!mine.count(key_2i(c.x, c.y - 1))) {
				out.append(Vector2(fx * 32.0f, fy * 32.0f));
				out.append(Vector2((fx + 1.0f) * 32.0f, fy * 32.0f));
			}
			if (!mine.count(key_2i(c.x + 1, c.y))) {
				out.append(Vector2((fx + 1.0f) * 32.0f, fy * 32.0f));
				out.append(Vector2((fx + 1.0f) * 32.0f, (fy + 1.0f) * 32.0f));
			}
			if (!mine.count(key_2i(c.x, c.y + 1))) {
				out.append(Vector2(fx * 32.0f, (fy + 1.0f) * 32.0f));
				out.append(Vector2((fx + 1.0f) * 32.0f, (fy + 1.0f) * 32.0f));
			}
			if (!mine.count(key_2i(c.x - 1, c.y))) {
				out.append(Vector2(fx * 32.0f, fy * 32.0f));
				out.append(Vector2(fx * 32.0f, (fy + 1.0f) * 32.0f));
			}
		}
	}
	return out;
}

bool UiCoreNative::ui_patch_has(const Dictionary &p_patch, Vector2i p_tile) const {
	Variant ov = p_patch.get("o", Array());
	if (ov.get_type() != Variant::ARRAY) return false;
	Array rows = ov;
	for (int64_t r = 0; r < rows.size(); ++r) {
		if (rows[r].get_type() != Variant::ARRAY) continue;
		Array row = rows[r];
		if (row.size() < 3 || (int32_t)(int64_t)row[0] != p_tile.y) continue;
		for (int64_t i = 1; i + 1 < row.size(); i += 2) {
			int32_t rx = (int32_t)(int64_t)row[i];
			int32_t rlen = (int32_t)(int64_t)row[i + 1];
			if (p_tile.x >= rx && p_tile.x < rx + rlen) {
				return true;
			}
		}
	}
	return false;
}

Dictionary UiCoreNative::ui_roboport_chunks(const PackedInt32Array &p_l) const {
	Dictionary at;
	Dictionary chunks;
	int64_t n = p_l.size();
	const int32_t *ptr = p_l.ptr();
	for (int64_t i = 0; i + 3 < n; i += 4) {
		at[Vector2i(ptr[i], ptr[i + 1])] = true;
		double x = (double)ptr[i] / 256.0;
		double y = (double)ptr[i + 1] / 256.0;
		double raw_r = (double)ptr[i + 3] / 256.0;
		double r = raw_r < 0.0 ? 0.0 : (raw_r > 4096.0 ? 4096.0 : raw_r);
		int cx0 = (int)std::ceil((x - r - 16.0) / 32.0);
		int cx1 = (int)std::floor((x + r - 16.0) / 32.0);
		int cy0 = (int)std::ceil((y - r - 16.0) / 32.0);
		int cy1 = (int)std::floor((y + r - 16.0) / 32.0);
		if (cx1 - cx0 > 512 || cy1 - cy0 > 512) {
			continue;
		}
		for (int cx = cx0; cx <= cx1; ++cx) {
			for (int cy = cy0; cy <= cy1; ++cy) {
				chunks[Vector2i(cx, cy)] = true;
			}
		}
	}
	Dictionary out;
	out[k_at] = at;
	out["chunks"] = chunks;
	return out;
}

bool UiCoreNative::ui_chunk_covered(Vector2i p_chunk, Vector2 p_character_at, int p_map_si,
		bool p_map_coverage_known, bool p_map_coverage_all, const Array &p_map_coverage,
		const Dictionary &p_roboport_chunks) const {
	if (!p_map_coverage_known || p_map_coverage_all) {
		return true;
	}
	if (p_map_si == 0) {
		Vector2 cc((float)p_chunk.x * 32.0f + 16.0f, (float)p_chunk.y * 32.0f + 16.0f);
		if (cc.distance_to(p_character_at) <= 112.0f) {
			return true;
		}
	}
	if (p_roboport_chunks.has(p_chunk)) {
		return true;
	}
	for (int64_t i = 0; i < p_map_coverage.size(); ++i) {
		Rect2i r = p_map_coverage[i];
		if (r.has_point(p_chunk)) {
			return true;
		}
	}
	return false;
}

Array UiCoreNative::ui_parse_trl(const Array &p_list) const {
	Array out;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::ARRAY) continue;
		Array r = p_list[i];
		if (r.size() < 13) continue;
		Dictionary d;
		d[k_id] = (int64_t)r[0];
		d[k_state] = String(r[1]);
		d["manual"] = (int64_t)r[2] == 1;
		d["stop"] = String(r[3]);
		d[k_group] = String(r[4]);
		d["carriages"] = (int64_t)r[5];
		d[k_unit] = (int64_t)r[6];
		d[k_position] = Vector2((float)(int64_t)r[7], (float)(int64_t)r[8]) / 256.0f;
		d[k_si] = (int64_t)r[9];
		d["speed"] = (double)(int64_t)r[10] / 1000.0;
		d["cargo"] = r[11].get_type() == Variant::ARRAY ? Array(r[11]) : Array();
		d["fluid"] = r[12].get_type() == Variant::ARRAY ? Array(r[12]) : Array();
		d["dist"] = r.size() >= 14 ? (int64_t)r[13] : (int64_t)-1;
		Array route;
		if (r.size() >= 16 && r[14].get_type() == Variant::ARRAY) {
			Array raw_r = r[14];
			route.resize(raw_r.size());
			for (int64_t j = 0; j < raw_r.size(); ++j) {
				route[j] = String(raw_r[j]);
			}
		}
		d["route"] = route;
		d["route_n"] = r.size() >= 16 ? (int64_t)r[15] : (int64_t)-1;
		out.append(d);
	}
	return out;
}

Array UiCoreNative::ui_parse_tsl(const Array &p_list) const {
	Array out;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::ARRAY) continue;
		Array r = p_list[i];
		if (r.size() < 8) continue;
		Dictionary d;
		d[k_si] = (int64_t)r[0];
		d[k_name] = String(r[1]);
		d["stops"] = (int64_t)r[2];
		d["trains"] = (int64_t)r[3];
		d["limit"] = (int64_t)r[4];
		d["unlimited"] = (int64_t)r[5];
		d["circuit_limit"] = (int64_t)r[6];
		d["disabled"] = (int64_t)r[7];
		out.append(d);
	}
	return out;
}

Dictionary UiCoreNative::ui_parse_tr(const Array &p_list) const {
	Dictionary trains;
	Dictionary train_of_unit;
	Dictionary stock_colors;
	for (int64_t i = 0; i < p_list.size(); ++i) {
		if (p_list[i].get_type() != Variant::ARRAY) continue;
		Array r = p_list[i];
		if (r.size() < 7) continue;
		int64_t id = (int64_t)r[0];
		Array units;
		Array raw_cols;
		if (r.size() >= 8 && r[7].get_type() == Variant::ARRAY) {
			raw_cols = r[7];
		}
		if (r[6].get_type() == Variant::ARRAY) {
			Array raw_u = r[6];
			for (int64_t j = 0; j < raw_u.size(); ++j) {
				int64_t u = (int64_t)raw_u[j];
				units.append(u);
				train_of_unit[u] = id;
				if (j < raw_cols.size()) {
					int64_t packed = (int64_t)raw_cols[j];
					if (packed >= 0) {
						stock_colors[u] = Color(
								float((packed >> 16) & 255) / 255.0f,
								float((packed >> 8) & 255) / 255.0f,
								float(packed & 255) / 255.0f,
								1.0f);
					}
				}
			}
		}
		Dictionary tr;
		tr[k_state] = String(r[1]);
		tr["manual"] = (int64_t)r[2] == 1;
		tr["speed"] = (double)(int64_t)r[3] / 1000.0;
		tr["station"] = (int64_t)r[4];
		tr["dest"] = String(r[5]);
		tr["carriages"] = units;
		trains[id] = tr;
	}
	Dictionary out;
	out["trains"] = trains;
	out["train_of_unit"] = train_of_unit;
	out["stock_colors"] = stock_colors;
	return out;
}

Dictionary UiCoreNative::ui_parse_eq(const Dictionary &p_msg) const {
	Array eq;
	if (p_msg.get("l", Variant()).get_type() == Variant::ARRAY) {
		Array raw = p_msg["l"];
		for (int64_t i = 0; i < raw.size(); ++i) {
			if (raw[i].get_type() != Variant::ARRAY) continue;
			Array r = raw[i];
			if (r.size() < 11) continue;
			Dictionary d;
			d[k_name] = String(r[0]);
			d[k_x] = (int64_t)r[1];
			d[k_y] = (int64_t)r[2];
			d[k_w] = (int64_t)r[3];
			d[k_h] = (int64_t)r[4];
			d[k_quality] = String(r[5]);
			d[k_energy] = (double)r[6];
			d["max_energy"] = (double)r[7];
			d["shield"] = (double)r[8];
			d["max_shield"] = (double)r[9];
			d["ghost"] = (int64_t)r[10] == 1;
			eq.append(d);
		}
	}
	Dictionary g;
	g[k_unit] = (int64_t)p_msg.get(k_u, 0);
	g[k_w] = (int64_t)p_msg.get(k_w, 0);
	g[k_h] = (int64_t)p_msg.get(k_h, 0);
	g["equipment"] = eq;
	g["shield"] = (int64_t)p_msg.get("sh", 0);
	g["max_shield"] = (int64_t)p_msg.get("msh", 0);
	g["battery"] = (double)p_msg.get("bat", 0.0);
	g["max_battery"] = (double)p_msg.get("mbat", 0.0);
	g["power"] = (double)p_msg.get("gen", 0.0);
	g["movement"] = (double)(int64_t)p_msg.get("mv", 0) / 1000.0;
	g["inventory"] = (int64_t)p_msg.get("inv", 0);
	g["movement_on"] = (int64_t)p_msg.get("mvon", 1) == 1;
	g["night_vision"] = (int64_t)p_msg.get("nv", 0) == 1;
	g["roboport_on"] = (int64_t)p_msg.get("rb", -1);
	if (p_msg.has("rp")) {
		g["roboports"] = p_msg["rp"]; // [max robots, charging spots, construction radius]; an older mod sends none
	}
	return g;
}

Array UiCoreNative::ui_parse_requests(const Variant &p_v) const {
	Array out;
	if (p_v.get_type() != Variant::ARRAY) return out;
	Array src = p_v;
	for (int64_t i = 0; i < src.size(); ++i) {
		if (src[i].get_type() != Variant::ARRAY) continue;
		Array r = src[i];
		if (r.size() < 3) continue;
		Dictionary d;
		d[k_item] = String(r[0]);
		d[k_min] = (int64_t)r[1];
		d[k_max] = (int64_t)r[2];
		d[k_quality] = r.size() >= 4 ? String(r[3]) : String("normal");
		out.append(d);
	}
	return out;
}

Array UiCoreNative::ui_pack_request_list(const Array &p_requests) const {
	Array out;
	for (int64_t i = 0; i < p_requests.size(); ++i) {
		if (p_requests[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary r = p_requests[i];
		Array rec;
		rec.append(String(r.get(k_item, "")));
		rec.append((int64_t)r.get(k_min, 0));
		rec.append((int64_t)r.get(k_max, -1));
		String q = String(r.get(k_quality, "normal"));
		if (q != "normal") {
			rec.append(q);
		}
		out.append(rec);
	}
	return out;
}

bool UiCoreNative::ui_same_record(const Dictionary &p_a, const Dictionary &p_b) const {
	String sa = String(p_a.get(k_src, ""));
	String sb = String(p_b.get(k_src, ""));
	if (sa != sb || p_a.is_empty()) {
		return false;
	}
	if (sa == "mine") {
		Variant va = p_a.get(k_path, Array());
		Variant vb = p_b.get(k_path, Array());
		if (va.get_type() != Variant::ARRAY || vb.get_type() != Variant::ARRAY) {
			return va.get_type() != Variant::ARRAY && vb.get_type() != Variant::ARRAY;
		}
		Array aa = va, ab = vb;
		if (aa.size() != ab.size()) return false;
		for (int64_t i = 0; i < aa.size(); ++i) {
			if ((int64_t)aa[i] != (int64_t)ab[i]) return false;
		}
		return true;
	}
	return (int64_t)p_a.get(k_ix, 0) == (int64_t)p_b.get(k_ix, 0);
}

Dictionary UiCoreNative::ui_recs_of(const Variant &p_list) const {
	Dictionary out;
	if (p_list.get_type() != Variant::ARRAY) return out;
	Array src = p_list;
	for (int64_t i = 0; i < src.size(); ++i) {
		if (src[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary r = src[i];
		int64_t slot = (int64_t)r.get(k_i, 0);
		if (slot < 1) continue;
		String s = String(r.get(k_src, ""));
		Dictionary d;
		d[k_src] = s;
		d[k_item] = String(r.get(k_item, ""));
		d[k_label] = String(r.get(k_label, ""));
		d[k_ic] = r.get(k_ic, Variant()).get_type() == Variant::ARRAY ? Array(r[k_ic]) : Array();
		if (s == "mine") {
			Array path;
			if (r.get(k_path, Variant()).get_type() == Variant::ARRAY) {
				Array rp = r[k_path];
				path.resize(rp.size());
				for (int64_t j = 0; j < rp.size(); ++j) {
					path[j] = (int64_t)rp[j];
				}
			}
			d[k_path] = path;
		} else {
			d[k_ix] = (int64_t)r.get(k_ix, 0);
		}
		out[slot] = d;
	}
	return out;
}

Dictionary UiCoreNative::ui_equipment_at(const Array &p_equipment, Vector2i p_cell) const {
	for (int64_t i = 0; i < p_equipment.size(); ++i) {
		if (p_equipment[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary e = p_equipment[i];
		int32_t ex = (int32_t)(int64_t)e.get(k_x, 0);
		int32_t ey = (int32_t)(int64_t)e.get(k_y, 0);
		int32_t ew = (int32_t)(int64_t)e.get(k_w, 0);
		int32_t eh = (int32_t)(int64_t)e.get(k_h, 0);
		if (p_cell.x >= ex && p_cell.x < ex + ew && p_cell.y >= ey && p_cell.y < ey + eh) {
			return e;
		}
	}
	return Dictionary();
}

Array UiCoreNative::ui_others_on(const Dictionary &p_other_players, const Array &p_players, int p_me_player) const {
	Array out;
	std::unordered_map<int64_t, std::pair<Color, String>> pmap;
	for (int64_t i = 0; i < p_players.size(); ++i) {
		if (p_players[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary p = p_players[i];
		int64_t idx = (int64_t)p.get(k_index, 0);
		pmap[idx] = std::make_pair(Color(p.get(k_color, Color(0.869f, 0.5f, 0.130f))), String(p.get(k_name, "")));
	}
	Array okeys = p_other_players.keys();
	for (int64_t i = 0; i < okeys.size(); ++i) {
		int64_t idx = (int64_t)okeys[i];
		if (idx == p_me_player) continue;
		if (p_other_players[okeys[i]].get_type() != Variant::ARRAY) continue;
		Array at = p_other_players[okeys[i]];
		if (at.size() < 2) continue;
		Color col(0.869f, 0.5f, 0.130f);
		String nm;
		auto it = pmap.find(idx);
		if (it != pmap.end()) {
			col = it->second.first;
			nm = it->second.second;
		}
		Array row;
		row.append(at[0]);
		row.append(at[1]);
		row.append(col);
		row.append(nm);
		out.append(row);
	}
	return out;
}

Dictionary UiCoreNative::ui_parse_hinfo(const Dictionary &p_msg, int64_t p_now_ms) const {
	Dictionary info;
	info[k_u] = (int64_t)p_msg.get(k_u, 0);
	Array mods;
	if (p_msg.get("pl", Variant()).get_type() == Variant::ARRAY) {
		Array pl = p_msg["pl"];
		if (pl.size() >= 2) {
			Array out_pl;
			out_pl.append((int64_t)pl[0]);
			out_pl.append((int64_t)pl[1]);
			info["pl"] = out_pl;
		}
	}
	if (p_msg.has("ox")) info["ox"] = 1;
	if (p_msg.has("ra")) info["ra"] = (int64_t)p_msg["ra"];
	if (p_msg.get("eff", Variant()).get_type() == Variant::DICTIONARY) {
		Dictionary eff_src = p_msg["eff"];
		Dictionary eff;
		Array ekeys = eff_src.keys();
		for (int64_t i = 0; i < ekeys.size(); ++i) {
			eff[String(ekeys[i])] = (int64_t)eff_src[ekeys[i]];
		}
		info["eff"] = eff;
	}
	if (p_msg.get(k_m, Variant()).get_type() == Variant::ARRAY) {
		Array ms = p_msg[k_m];
		for (int64_t i = 0; i < ms.size(); ++i) {
			if (ms[i].get_type() != Variant::ARRAY) continue;
			Array r = ms[i];
			if (r.size() >= 2) {
				Array mrow;
				mrow.append(String(r[0]));
				mrow.append((int64_t)r[1]);
				mrow.append(r.size() >= 3 ? String(r[2]) : String("normal"));
				mods.append(mrow);
			}
		}
	}
	info[k_m] = mods;
	if (p_msg.has("b")) info["b"] = (int64_t)p_msg["b"];
	if (p_msg.has(k_n)) info[k_n] = (int64_t)p_msg[k_n];
	if (p_msg.has("de")) info["de"] = (int64_t)p_msg["de"];
	if (p_msg.has("rn") && p_msg["rn"].get_type() == Variant::ARRAY) {
		Array links;
		Array flat = p_msg["rn"];
		for (int64_t i = 0; i + 1 < flat.size(); i += 2) {
			links.append(Vector2((float)(int64_t)flat[i], (float)(int64_t)flat[i + 1]) / 256.0f);
		}
		info["rn"] = links;
	}
	if (p_msg.get("el", Variant()).get_type() == Variant::DICTIONARY) {
		Dictionary src_el = p_msg["el"];
		Dictionary el;
		el["e"] = (double)src_el.get("e", 0.0);
		el["b"] = (double)src_el.get("b", 0.0);
		el["mx"] = (double)src_el.get("mx", 0.0);
		el["mn"] = (double)src_el.get("mn", 0.0);
		info["el"] = el;
	}
	Array inv;
	if (p_msg.get("inv", Variant()).get_type() == Variant::ARRAY) {
		Array raw_inv = p_msg["inv"];
		for (int64_t i = 0; i < raw_inv.size(); ++i) {
			if (raw_inv[i].get_type() != Variant::ARRAY) continue;
			Array rec = raw_inv[i];
			if (rec.size() < 2 || rec[1].get_type() != Variant::ARRAY) continue;
			Array items;
			Array raw_it = rec[1];
			for (int64_t j = 0; j < raw_it.size(); ++j) {
				if (raw_it[j].get_type() != Variant::ARRAY) continue;
				Array it = raw_it[j];
				if (it.size() >= 2) {
					Array row;
					row.append(String(it[0]));
					row.append((int64_t)it[1]);
					row.append(it.size() >= 3 ? String(it[2]) : String("normal"));
					items.append(row);
				}
			}
			if (!items.is_empty()) {
				Array role_row;
				role_row.append(String(rec[0]));
				role_row.append(items);
				inv.append(role_row);
			}
		}
	}
	if (!inv.is_empty()) info["inv"] = inv;
	if (p_msg.has("pr")) info["pr"] = (int64_t)p_msg["pr"];
	if (p_msg.has("ps")) info["ps"] = (int64_t)p_msg["ps"];
	if (p_msg.has("bn")) info["bn"] = (int64_t)p_msg["bn"];
	if (p_msg.get("io", Variant()).get_type() == Variant::DICTIONARY) {
		Dictionary src_io = p_msg["io"];
		Dictionary io;
		const char *io_keys[2] = { "i", "o" };
		for (int k = 0; k < 2; ++k) {
			String ik = String::utf8(io_keys[k]);
			Array rows;
			if (src_io.get(ik, Variant()).get_type() == Variant::ARRAY) {
				Array raw_r = src_io[ik];
				for (int64_t j = 0; j < raw_r.size(); ++j) {
					if (raw_r[j].get_type() != Variant::ARRAY) continue;
					Array r = raw_r[j];
					if (r.size() >= 3) {
						Array row;
						row.append(String(r[0]));
						row.append(String(r[1]));
						row.append((int64_t)r[2]);
						if (r.size() > 3) row.append((double)r[3]); // a product's chance
						rows.append(row);
					}
				}
			}
			io[ik] = rows;
		}
		info["io"] = io;
	}
	if (p_msg.get("fl", Variant()).get_type() == Variant::ARRAY) {
		Array fl;
		Array raw_fl = p_msg["fl"];
		for (int64_t i = 0; i < raw_fl.size(); ++i) {
			if (raw_fl[i].get_type() != Variant::DICTIONARY) continue;
			Dictionary bd = raw_fl[i];
			String fname = String(bd.get("fluid", ""));
			if (!fname.is_empty()) {
				Dictionary fentry;
				fentry["fluid"] = fname;
				fentry["amount"] = (int64_t)bd.get("amount", 0);
				fentry["capacity"] = (int64_t)bd.get("capacity", 0);
				fentry["temperature"] = (int64_t)bd.get("temperature", 15);
				fl.append(fentry);
			}
		}
		if (!fl.is_empty()) info["fl"] = fl;
	}
	if (p_msg.get("ln", Variant()).get_type() == Variant::DICTIONARY) {
		info["ln"] = Dictionary(p_msg["ln"]).duplicate(true);
	}
	info[k_at] = p_now_ms;
	return info;
}

Array UiCoreNative::ui_expire_predicted_crafts(const Array &p_pending_crafts, const Array &p_server_queue,
		int64_t p_now_ms, int p_last_cq_tick, int p_max_ticks, int p_max_ms) const {
	std::unordered_map<std::string, int64_t> scounts;
	for (int64_t i = 0; i < p_server_queue.size(); ++i) {
		if (p_server_queue[i].get_type() == Variant::DICTIONARY) {
			Dictionary e = p_server_queue[i];
			scounts[String(e.get(k_recipe, "")).utf8().get_data()] += (int64_t)e.get(k_count, 0);
		}
	}
	Array kept;
	for (int64_t i = 0; i < p_pending_crafts.size(); ++i) {
		if (p_pending_crafts[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary p = p_pending_crafts[i];
		int64_t age = p_now_ms - (int64_t)p.get(k_at, 0);
		int ptick = (int)p.get("tick", 0);
		int64_t base = (int64_t)p.get("base", 0);
		int64_t cur = scounts[String(p.get(k_recipe, "")).utf8().get_data()];
		if (age < p_max_ms && p_last_cq_tick <= ptick + p_max_ticks && cur <= base) {
			kept.append(p);
		}
	}
	return kept;
}

Array UiCoreNative::ui_build_craft_queue(const Array &p_server_queue, const Array &p_pending_crafts) const {
	Array entries = p_server_queue.duplicate();
	for (int64_t i = 0; i < p_pending_crafts.size(); ++i) {
		if (p_pending_crafts[i].get_type() != Variant::DICTIONARY) continue;
		Dictionary p = p_pending_crafts[i];
		String prec = String(p.get(k_recipe, ""));
		int64_t pcnt = (int64_t)p.get(k_count, 0);
		if (!entries.is_empty() && entries[entries.size() - 1].get_type() == Variant::DICTIONARY) {
			Dictionary last = entries[entries.size() - 1];
			if (String(last.get(k_recipe, "")) == prec) {
				Dictionary dup = last.duplicate();
				dup[k_count] = (int64_t)dup.get(k_count, 0) + pcnt;
				entries[entries.size() - 1] = dup;
				continue;
			}
		}
		Dictionary e;
		e[k_recipe] = prec;
		e[k_count] = pcnt;
		e[k_progress] = 0.0;
		e[k_predicted] = true;
		entries.append(e);
	}
	int64_t total_size = 0;
	for (int64_t i = 0; i < entries.size(); ++i) {
		if (entries[i].get_type() == Variant::DICTIONARY) {
			total_size += (int64_t)Dictionary(entries[i]).get(k_count, 1);
		}
	}
	Array out;
	out.append(entries);
	out.append(total_size);
	return out;
}

// ============================================================================
// Bindings
// ============================================================================

void UiCoreNative::_bind_methods() {
	// bp_string.gd
	ClassDB::bind_method(D_METHOD("bp_decode", "text"), &UiCoreNative::bp_decode);
	ClassDB::bind_method(D_METHOD("bp_encode", "record"), &UiCoreNative::bp_encode);
	ClassDB::bind_method(D_METHOD("bp_plain", "v"), &UiCoreNative::bp_plain);
	ClassDB::bind_method(D_METHOD("bp_kind", "record"), &UiCoreNative::bp_kind);
	ClassDB::bind_method(D_METHOD("bp_item_of", "record"), &UiCoreNative::bp_item_of);
	ClassDB::bind_method(D_METHOD("bp_body", "record"), &UiCoreNative::bp_body);
	ClassDB::bind_method(D_METHOD("bp_icons", "record"), &UiCoreNative::bp_icons);
	ClassDB::bind_method(D_METHOD("bp_set_icons", "record", "list"), &UiCoreNative::bp_set_icons);
	ClassDB::bind_method(D_METHOD("bp_components", "record"), &UiCoreNative::bp_components);
	ClassDB::bind_method(D_METHOD("bp_remove_component", "record", "name", "what"), &UiCoreNative::bp_remove_component);
	ClassDB::bind_method(D_METHOD("bp_pages", "record"), &UiCoreNative::bp_pages);
	ClassDB::bind_method(D_METHOD("bp_set_pages", "record", "list"), &UiCoreNative::bp_set_pages);
	ClassDB::bind_method(D_METHOD("bp_upgrade", "record", "planner"), &UiCoreNative::bp_upgrade);

	// rich_text.gd
	ClassDB::bind_method(D_METHOD("rich_color_of", "value"), &UiCoreNative::rich_color_of);
	ClassDB::bind_method(D_METHOD("rich_parse", "text"), &UiCoreNative::rich_parse);
	ClassDB::bind_method(D_METHOD("rich_has_tags", "text"), &UiCoreNative::rich_has_tags);
	ClassDB::bind_method(D_METHOD("rich_gps_of", "meta"), &UiCoreNative::rich_gps_of);
	ClassDB::bind_method(D_METHOD("rich_plain", "text", "pretty_fn"), &UiCoreNative::rich_plain, DEFVAL(Callable()));

	// info_text.gd
	ClassDB::bind_method(D_METHOD("info_num", "v"), &UiCoreNative::info_num);
	ClassDB::bind_method(D_METHOD("info_si", "v", "unit"), &UiCoreNative::info_si);
	ClassDB::bind_method(D_METHOD("info_seconds", "s"), &UiCoreNative::info_seconds);
	ClassDB::bind_method(D_METHOD("info_amount_text", "amount", "fine"), &UiCoreNative::info_amount_text, DEFVAL(Array()));
	ClassDB::bind_method(D_METHOD("info_tooltip_health", "d", "tooltip_full"), &UiCoreNative::info_tooltip_health);
	ClassDB::bind_method(D_METHOD("info_entity_lines", "d", "tooltip", "tooltip_full", "pretty_fn"), &UiCoreNative::info_entity_lines, DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("info_item_lines", "d", "tooltip", "tooltip_full", "pretty_fn"), &UiCoreNative::info_item_lines, DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("info_trigger_text", "detail", "trigger", "pretty_fn", "entity_fn"), &UiCoreNative::info_trigger_text, DEFVAL(Callable()), DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("info_effect_line", "e", "recipe_fn", "pretty_fn", "mod_desc_fn"), &UiCoreNative::info_effect_line, DEFVAL(Callable()), DEFVAL(Callable()), DEFVAL(Callable()));

	// smooth_bar.gd
	ClassDB::bind_method(D_METHOD("smooth_bar_report", "state", "v", "per_second", "running", "now_ms", "tick", "wraps", "wait_ms", "rises"), &UiCoreNative::smooth_bar_report);
	ClassDB::bind_method(D_METHOD("smooth_bar_advance", "state", "delta", "now_ms", "wraps", "wait_ms"), &UiCoreNative::smooth_bar_advance);

	// pins.gd & pins_hud.gd
	ClassDB::bind_method(D_METHOD("pins_distance_text", "d"), &UiCoreNative::pins_distance_text);
	ClassDB::bind_method(D_METHOD("pins_place_near", "list", "at", "si", "near_dist"), &UiCoreNative::pins_place_near);
	ClassDB::bind_method(D_METHOD("pins_by_index", "list", "index"), &UiCoreNative::pins_by_index);
	ClassDB::bind_method(D_METHOD("pins_of_unit", "list", "unit"), &UiCoreNative::pins_of_unit);
	ClassDB::bind_method(D_METHOD("pins_apply_pinp", "list", "msg_l", "msg_g"), &UiCoreNative::pins_apply_pinp);
	ClassDB::bind_method(D_METHOD("pins_edge_point", "view", "p", "inset"), &UiCoreNative::pins_edge_point);
	ClassDB::bind_method(D_METHOD("pins_unproject_3d", "cam_xform", "cam_proj", "cam_near", "to_self", "view_size", "world_pos"), &UiCoreNative::pins_unproject_3d);
	ClassDB::bind_method(D_METHOD("pins_pack_hud", "pins_list", "shown_si", "has_char", "char_at", "resolved_positions", "world_heights", "map_open", "map_screen_pts", "cam_xform", "cam_proj", "cam_near", "to_self", "view_size", "ui_scale"), &UiCoreNative::pins_pack_hud);

	// mod_owners.gd
	ClassDB::bind_method(D_METHOD("mod_owners_set_rows", "rows"), &UiCoreNative::mod_owners_set_rows);
	ClassDB::bind_method(D_METHOD("mod_owners_chain_of", "owners", "kind", "name"), &UiCoreNative::mod_owners_chain_of);
	ClassDB::bind_method(D_METHOD("mod_owners_text", "owners", "kind", "name", "title_fn"), &UiCoreNative::mod_owners_text, DEFVAL(Callable()));

	// pedia_cache.gd & recipe_ahead.gd
	ClassDB::bind_method(D_METHOD("pedia_is_cacheable_kind", "kind"), &UiCoreNative::pedia_is_cacheable_kind);
	ClassDB::bind_method(D_METHOD("pedia_filter_pages", "pages"), &UiCoreNative::pedia_filter_pages);
	ClassDB::bind_method(D_METHOD("pedia_validate_payload", "raw", "expected_version", "fp"), &UiCoreNative::pedia_validate_payload);
	ClassDB::bind_method(D_METHOD("recipe_ahead_queue", "recipes", "pedia_index", "pedia_pages"), &UiCoreNative::recipe_ahead_queue);

	// planner_model.gd
	ClassDB::bind_method(D_METHOD("planner_split_parts", "text", "part_size"), &UiCoreNative::planner_split_parts);
	ClassDB::bind_method(D_METHOD("planner_join_parts", "parts"), &UiCoreNative::planner_join_parts);
	ClassDB::bind_method(D_METHOD("planner_unlocked_qualities", "qualities"), &UiCoreNative::planner_unlocked_qualities);
	ClassDB::bind_method(D_METHOD("planner_parse_bpl", "list"), &UiCoreNative::planner_parse_bpl);
	ClassDB::bind_method(D_METHOD("planner_parse_quals", "list"), &UiCoreNative::planner_parse_quals);

	// map_search.gd
	ClassDB::bind_method(D_METHOD("map_search_clean", "text"), &UiCoreNative::map_search_clean);
	ClassDB::bind_method(D_METHOD("map_search_cell_edges", "keys_or_cells", "cell_size"), &UiCoreNative::map_search_cell_edges);
	ClassDB::bind_method(D_METHOD("map_search_tags_matching", "tags", "needle", "pretty_fn"), &UiCoreNative::map_search_tags_matching, DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("map_search_unpack_found", "msg", "recipe_fn", "entity_fn", "plain_fn"), &UiCoreNative::map_search_unpack_found, DEFVAL(Callable()), DEFVAL(Callable()), DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("map_search_build", "found", "tags", "needle", "centre", "picked", "pretty_fn", "plain_fn"), &UiCoreNative::map_search_build, DEFVAL(Callable()), DEFVAL(Callable()));

	// ui_skins.gd
	ClassDB::bind_method(D_METHOD("ui_skin_resolve", "setting_value", "look_id", "look_skin", "cli", "known_skins"), &UiCoreNative::ui_skin_resolve);
	ClassDB::bind_method(D_METHOD("ui_skin_rounded_rect_rgba8", "w", "h", "r", "bw", "fill", "border"), &UiCoreNative::ui_skin_rounded_rect_rgba8);
	ClassDB::bind_method(D_METHOD("ui_skin_checkbox_rgba8", "size", "r", "bw", "fill", "border", "checked", "tick_color"), &UiCoreNative::ui_skin_checkbox_rgba8);
	ClassDB::bind_method(D_METHOD("ui_skin_bevel_rgba8", "w", "h", "bw", "bg", "hi", "lo", "border"), &UiCoreNative::ui_skin_bevel_rgba8);

	// ui_sounds.gd
	ClassDB::bind_method(D_METHOD("ui_sounds_parse_lua", "text"), &UiCoreNative::ui_sounds_parse_lua);

	// research_window.gd
	ClassDB::bind_method(D_METHOD("research_sorted_techs", "techs"), &UiCoreNative::research_sorted_techs);
	ClassDB::bind_method(D_METHOD("research_list_order", "techs", "sorted", "essential_only", "selected"), &UiCoreNative::research_list_order);
	ClassDB::bind_method(D_METHOD("research_missing_prerequisites", "techs", "tech", "queued"), &UiCoreNative::research_missing_prerequisites);
	ClassDB::bind_method(D_METHOD("research_chain_blocked_map", "techs"), &UiCoreNative::research_chain_blocked_map);
	ClassDB::bind_method(D_METHOD("research_slot_state", "techs", "tech", "research_chain", "orange_factorio", "queued", "blocked_cache"), &UiCoreNative::research_slot_state);
	ClassDB::bind_method(D_METHOD("research_required_by", "techs", "sorted", "tech"), &UiCoreNative::research_required_by);
	ClassDB::bind_method(D_METHOD("research_matches", "techs", "tech", "query", "title", "recipe_fn"), &UiCoreNative::research_matches, DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("research_build_tree_layout", "techs", "sorted", "selected", "essential_only", "cell", "big", "gap", "margin", "view", "scale"), &UiCoreNative::research_build_tree_layout);

	// ui_model.gd
	ClassDB::bind_method(D_METHOD("ui_slot_dicts", "slots", "min_size"), &UiCoreNative::ui_slot_dicts, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("ui_diff_slots", "prev_slots", "prev_highlights", "new_slots", "track_highlights", "now_ms"), &UiCoreNative::ui_diff_slots);
	ClassDB::bind_method(D_METHOD("ui_refill_slot", "slots", "item", "quality"), &UiCoreNative::ui_refill_slot);
	ClassDB::bind_method(D_METHOD("ui_built_quality", "slots", "item", "wanted"), &UiCoreNative::ui_built_quality);
	ClassDB::bind_method(D_METHOD("ui_spend_from_slots", "main_slots", "spent", "spent_hand", "spent_held", "spent_quality"), &UiCoreNative::ui_spend_from_slots);
	ClassDB::bind_method(D_METHOD("ui_update_craftable", "recipes", "counts"), &UiCoreNative::ui_update_craftable);
	ClassDB::bind_method(D_METHOD("ui_craftable_now", "r", "n", "pending_crafts", "recipes", "counts"), &UiCoreNative::ui_craftable_now);
	ClassDB::bind_method(D_METHOD("ui_total_raw", "name", "recipes", "given", "max_depth"), &UiCoreNative::ui_total_raw);
	ClassDB::bind_method(D_METHOD("ui_short_ingredients", "r", "recipes", "counts", "max_depth"), &UiCoreNative::ui_short_ingredients);
	ClassDB::bind_method(D_METHOD("ui_apply_recipe_details", "rdet", "craftable", "hand_categories", "group_order"), &UiCoreNative::ui_apply_recipe_details);
	ClassDB::bind_method(D_METHOD("ui_made_in", "categories", "category_machines", "pedia_made_in"), &UiCoreNative::ui_made_in);
	ClassDB::bind_method(D_METHOD("ui_parse_techs", "list"), &UiCoreNative::ui_parse_techs);
	ClassDB::bind_method(D_METHOD("ui_territory_borders", "territories"), &UiCoreNative::ui_territory_borders);
	ClassDB::bind_method(D_METHOD("ui_patch_has", "patch", "tile"), &UiCoreNative::ui_patch_has);
	ClassDB::bind_method(D_METHOD("ui_roboport_chunks", "l"), &UiCoreNative::ui_roboport_chunks);
	ClassDB::bind_method(D_METHOD("ui_chunk_covered", "chunk", "character_at", "map_si", "map_coverage_known", "map_coverage_all", "map_coverage", "roboport_chunks"), &UiCoreNative::ui_chunk_covered);
	ClassDB::bind_method(D_METHOD("ui_parse_trl", "list"), &UiCoreNative::ui_parse_trl);
	ClassDB::bind_method(D_METHOD("ui_parse_tsl", "list"), &UiCoreNative::ui_parse_tsl);
	ClassDB::bind_method(D_METHOD("ui_parse_tr", "list"), &UiCoreNative::ui_parse_tr);
	ClassDB::bind_method(D_METHOD("ui_parse_eq", "msg"), &UiCoreNative::ui_parse_eq);
	ClassDB::bind_method(D_METHOD("ui_parse_requests", "v"), &UiCoreNative::ui_parse_requests);
	ClassDB::bind_method(D_METHOD("ui_pack_request_list", "requests"), &UiCoreNative::ui_pack_request_list);
	ClassDB::bind_method(D_METHOD("ui_same_record", "a", "b"), &UiCoreNative::ui_same_record);
	ClassDB::bind_method(D_METHOD("ui_recs_of", "list"), &UiCoreNative::ui_recs_of);
	ClassDB::bind_method(D_METHOD("ui_equipment_at", "equipment", "cell"), &UiCoreNative::ui_equipment_at);
	ClassDB::bind_method(D_METHOD("ui_others_on", "other_players", "players", "me_player"), &UiCoreNative::ui_others_on);
	ClassDB::bind_method(D_METHOD("ui_parse_hinfo", "msg", "now_ms"), &UiCoreNative::ui_parse_hinfo);
	ClassDB::bind_method(D_METHOD("ui_expire_predicted_crafts", "pending_crafts", "server_queue", "now_ms", "last_cq_tick", "max_ticks", "max_ms"), &UiCoreNative::ui_expire_predicted_crafts);
	ClassDB::bind_method(D_METHOD("ui_build_craft_queue", "server_queue", "pending_crafts"), &UiCoreNative::ui_build_craft_queue);
}
