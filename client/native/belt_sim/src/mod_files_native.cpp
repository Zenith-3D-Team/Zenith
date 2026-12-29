#include "mod_files_native.h"
#include "dict_set.h"

#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

using namespace godot;

namespace {

constexpr double PI_D = 3.14159265358979323846;

inline uint16_t read_u16(const uint8_t *p_b) {
	return (uint16_t)p_b[0] | ((uint16_t)p_b[1] << 8);
}

inline uint32_t read_u32(const uint8_t *p_b) {
	return (uint32_t)p_b[0] | ((uint32_t)p_b[1] << 8) | ((uint32_t)p_b[2] << 16) | ((uint32_t)p_b[3] << 24);
}

inline int posmod_i(int a, int m) {
	if (m <= 0) {
		return 0;
	}
	int r = a % m;
	return r < 0 ? r + m : r;
}

void collect_dir_files(const String &p_root, const String &p_rel_prefix, bool p_recursive,
		PackedStringArray &r_out) {
	const String full_dir = p_rel_prefix.is_empty() ? p_root : p_root.path_join(p_rel_prefix);
	Ref<DirAccess> da = DirAccess::open(full_dir);
	if (da.is_null()) {
		return;
	}
	PackedStringArray files = da->get_files();
	files.sort();
	for (int i = 0; i < files.size(); i++) {
		const String &f = files[i];
		r_out.push_back(p_rel_prefix.is_empty() ? f : (p_rel_prefix + String("/") + f));
	}
	if (!p_recursive) {
		return;
	}
	PackedStringArray dirs = da->get_directories();
	dirs.sort();
	for (int i = 0; i < dirs.size(); i++) {
		const String &d = dirs[i];
		if (d.begins_with(".")) {
			continue;
		}
		const String sub_rel = p_rel_prefix.is_empty() ? d : (p_rel_prefix + String("/") + d);
		collect_dir_files(p_root, sub_rel, true, r_out);
	}
}

int anim_steps(const Dictionary &p_a, const StringName &p_sn_q, const StringName &p_sn_f,
		const StringName &p_sn_m) {
	const Variant qv = p_a.get(p_sn_q, Variant());
	int steps = 1;
	if (qv.get_type() == Variant::ARRAY) {
		steps = (int)((Array)qv).size();
	} else {
		steps = std::max(1, (int)p_a.get(p_sn_f, 1));
	}
	const String m = p_a.get(p_sn_m, "");
	if (m == "forward-then-backward") {
		return std::max(1, steps * 2 - 2);
	}
	return steps;
}

Dictionary merge_dict_recursive(const Dictionary &p_base, const Dictionary &p_override, bool p_overwrite,
		const ModFilesNative *p_self) {
	Dictionary out = p_base.duplicate(true);
	const Array keys = p_override.keys();
	for (int i = 0; i < keys.size(); i++) {
		const Variant &k = keys[i];
		const Variant &v = p_override[k];
		if (v.get_type() == Variant::DICTIONARY && out.has(k) && out[k].get_type() == Variant::DICTIONARY) {
			out[k] = merge_dict_recursive((Dictionary)out[k], (Dictionary)v, p_overwrite, p_self);
		} else if (p_overwrite || !out.has(k)) {
			if (v.get_type() == Variant::STRING) {
				out[k] = p_self->normalize_mod_path((String)v);
			} else if (v.get_type() == Variant::DICTIONARY) {
				out[k] = merge_dict_recursive(Dictionary(), (Dictionary)v, true, p_self);
			} else {
				out[k] = v;
			}
		}
	}
	return out;
}

} // namespace

ModFilesNative::ModFilesNative() :
		sn_icons("icons"),
		sn_tiles("tiles"),
		sn_decor("decor"),
		sn_ents("ents"),
		sn_sprites("sprites"),
		sn_looks("looks"),
		sn_n("n"),
		sn_e("e"),
		sn_s("s"),
		sn_w("w"),
		sn_kn("kn"),
		sn_ke("ke"),
		sn_ks("ks"),
		sn_kw("kw"),
		sn_q("q"),
		sn_f("f"),
		sn_m("m"),
		sn_o("o"),
		sn_l("l"),
		sn_fs("fs"),
		sn_p("p"),
		sn_st("st"),
		sn_x("x"),
		sn_y("y"),
		sn_px("px"),
		sn_lo("lo"),
		sn_hi("hi"),
		sn_size("size"),
		sn_placed("placed"),
		sn_center_offset("center_offset"),
		sn_uv_rect("uv_rect") {
}

void ModFilesNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("split_path", "path"), &ModFilesNative::split_path);
	ClassDB::bind_method(D_METHOD("zip_index", "path"), &ModFilesNative::zip_index);
	ClassDB::bind_method(D_METHOD("find_zip_info_root", "files"), &ModFilesNative::find_zip_info_root);
	ClassDB::bind_method(D_METHOD("zip_read_entry", "file", "entry"), &ModFilesNative::zip_read_entry);
	ClassDB::bind_method(D_METHOD("files_in_zip", "files", "mod", "root", "dir"), &ModFilesNative::files_in_zip);
	ClassDB::bind_method(D_METHOD("index_directory", "dir", "recursive"),
			&ModFilesNative::index_directory, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("compare_versions", "a", "b"), &ModFilesNative::compare_versions);
	ClassDB::bind_method(D_METHOD("newer_version", "a", "b"), &ModFilesNative::newer_version);

	ClassDB::bind_method(D_METHOD("normalize_mod_path", "path"), &ModFilesNative::normalize_mod_path);
	ClassDB::bind_method(D_METHOD("merge_graphics_parts", "parts"), &ModFilesNative::merge_graphics_parts);
	ClassDB::bind_method(D_METHOD("merge_prototype_paths", "base", "override", "overwrite"),
			&ModFilesNative::merge_prototype_paths, DEFVAL(true));

	ClassDB::bind_method(D_METHOD("tint_rgba_bytes", "data", "tint"), &ModFilesNative::tint_rgba_bytes);
	ClassDB::bind_method(D_METHOD("tint_image", "img", "tint"), &ModFilesNative::tint_image);
	ClassDB::bind_method(D_METHOD("compute_density", "layers", "base_px", "max_density"),
			&ModFilesNative::compute_density, DEFVAL(64.0), DEFVAL(128.0));
	ClassDB::bind_method(D_METHOD("dir_key", "rec", "direction"), &ModFilesNative::dir_key);
	ClassDB::bind_method(D_METHOD("frame_src", "layer", "anim", "g"), &ModFilesNative::frame_src);
	ClassDB::bind_method(D_METHOD("plan_standin_layers", "layers", "work", "with_anim", "max_px", "base_px",
								 "max_density"),
			&ModFilesNative::plan_standin_layers, DEFVAL(2048.0), DEFVAL(64.0), DEFVAL(128.0));
	ClassDB::bind_method(D_METHOD("pack_quad_spec", "width", "height", "centre", "px", "pitch_deg"),
			&ModFilesNative::pack_quad_spec, DEFVAL(48.0));
	ClassDB::bind_method(D_METHOD("pack_quad_uv_arrays", "size", "center_offset", "uv_rect"),
			&ModFilesNative::pack_quad_uv_arrays, DEFVAL(Rect2(0.0f, 0.0f, 1.0f, 1.0f)));
	ClassDB::bind_method(D_METHOD("pack_standin_instances", "positions", "lifts", "running", "pitch_deg"),
			&ModFilesNative::pack_standin_instances, DEFVAL(48.0));
}

PackedStringArray ModFilesNative::split_path(const String &p_path) const {
	PackedStringArray out;
	out.resize(2);
	if (p_path.begins_with("__")) {
		const int end = p_path.find("__/", 2);
		if (end > 2) {
			out.set(0, p_path.substr(2, end - 2));
			out.set(1, p_path.substr(end + 3));
			return out;
		}
	}
	const int slash = p_path.find("/");
	if (slash > 0) {
		out.set(0, p_path.substr(0, slash));
		out.set(1, p_path.substr(slash + 1));
		return out;
	}
	out.set(0, String());
	out.set(1, p_path);
	return out;
}

Dictionary ModFilesNative::zip_index(const String &p_path) const {
	Dictionary out;
	Ref<FileAccess> f = FileAccess::open(p_path, FileAccess::READ);
	if (f.is_null()) {
		return out;
	}
	const uint64_t length = f->get_length();
	if (length < 22) {
		return out;
	}
	const uint64_t tail_len = std::min<uint64_t>(length, 65557ULL);
	f->seek(length - tail_len);
	const PackedByteArray tail = f->get_buffer((int64_t)tail_len);
	if ((uint64_t)tail.size() < 22) {
		return out;
	}
	const uint8_t *tptr = tail.ptr();
	int64_t eocd = -1;
	for (int64_t i = (int64_t)tail.size() - 22; i >= 0; i--) {
		if (read_u32(tptr + i) == 0x06054b50U) {
			eocd = i;
			break;
		}
	}
	if (eocd < 0) {
		return out;
	}
	const uint16_t count = read_u16(tptr + eocd + 10);
	const uint32_t cd_size = read_u32(tptr + eocd + 12);
	const uint32_t cd_at = read_u32(tptr + eocd + 16);
	if ((uint64_t)cd_at + (uint64_t)cd_size > length || cd_size == 0) {
		return out;
	}
	f->seek(cd_at);
	const PackedByteArray cd = f->get_buffer((int64_t)cd_size);
	const int64_t cd_len = cd.size();
	const uint8_t *cptr = cd.ptr();

	int64_t at = 0;
	for (uint16_t idx = 0; idx < count; idx++) {
		if (at + 46 > cd_len || read_u32(cptr + at) != 0x02014b50U) {
			break;
		}
		const uint16_t name_len = read_u16(cptr + at + 28);
		const uint16_t extra_len = read_u16(cptr + at + 30);
		const uint16_t comment_len = read_u16(cptr + at + 32);
		const int64_t skip = (int64_t)name_len + (int64_t)extra_len + (int64_t)comment_len;
		if (at + 46 + (int64_t)name_len > cd_len) {
			break;
		}
		String name;
		if (name_len > 0) {
			name = String::utf8((const char *)(cptr + at + 46), (int)name_len);
		}
		PackedInt64Array rec;
		rec.resize(5);
		int64_t *rw = rec.ptrw();
		rw[0] = (int64_t)read_u16(cptr + at + 10);
		rw[1] = (int64_t)read_u32(cptr + at + 16);
		rw[2] = (int64_t)read_u32(cptr + at + 20);
		rw[3] = (int64_t)read_u32(cptr + at + 24);
		rw[4] = (int64_t)read_u32(cptr + at + 42);
		out[name] = rec;
		at += 46 + skip;
	}
	return out;
}

String ModFilesNative::find_zip_info_root(const Dictionary &p_files) const {
	String root;
	bool found = false;
	const Array keys = p_files.keys();
	for (int i = 0; i < keys.size(); i++) {
		const String f = keys[i];
		if (f.ends_with("info.json") && f.count("/") <= 1) {
			if (!found || f.length() < root.length() + 9) {
				root = f.substr(0, f.length() - 9);
				found = true;
			}
		}
	}
	return root;
}

PackedByteArray ModFilesNative::zip_read_entry(const Ref<FileAccess> &p_file, const PackedInt64Array &p_entry) const {
	if (p_file.is_null() || p_entry.size() < 5) {
		return PackedByteArray();
	}
	const int64_t method = p_entry[0];
	const int64_t crc32 = p_entry[1];
	const int64_t comp_size = p_entry[2];
	const int64_t uncomp_size = p_entry[3];
	const int64_t local_off = p_entry[4];
	if (uncomp_size <= 0 || comp_size < 0 || local_off < 0) {
		return PackedByteArray();
	}
	// Check the length before making room: deflate unpacks to at most 1032 times its packed length.
	if (method == 8 && (uncomp_size - 1024) / 1032 > comp_size) {
		return PackedByteArray();
	}
	p_file->seek((uint64_t)local_off);
	const PackedByteArray head = p_file->get_buffer(30);
	if (head.size() < 30) {
		return PackedByteArray();
	}
	const uint8_t *hptr = head.ptr();
	if (read_u32(hptr) != 0x04034b50U) {
		return PackedByteArray();
	}
	const uint64_t data_off = (uint64_t)local_off + 30ULL + (uint64_t)read_u16(hptr + 26) + (uint64_t)read_u16(hptr + 28);
	p_file->seek(data_off);
	const PackedByteArray data = p_file->get_buffer(comp_size);
	if (data.size() != comp_size) {
		return PackedByteArray();
	}
	if (method == 0) {
		return data;
	}
	if (method != 8) {
		return PackedByteArray();
	}
	PackedByteArray gz;
	gz.resize(10 + data.size() + 8);
	uint8_t *gw = gz.ptrw();
	gw[0] = 0x1f;
	gw[1] = 0x8b;
	gw[2] = 8;
	gw[3] = 0;
	gw[4] = 0;
	gw[5] = 0;
	gw[6] = 0;
	gw[7] = 0;
	gw[8] = 0;
	gw[9] = 0xff;
	if (data.size() > 0) {
		std::memcpy(gw + 10, data.ptr(), (size_t)data.size());
	}
	uint8_t *tr = gw + 10 + data.size();
	const uint32_t crc_u = (uint32_t)(crc32 & 0xffffffffLL);
	const uint32_t sz_u = (uint32_t)(uncomp_size & 0xffffffffLL);
	tr[0] = (uint8_t)(crc_u & 0xffU);
	tr[1] = (uint8_t)((crc_u >> 8) & 0xffU);
	tr[2] = (uint8_t)((crc_u >> 16) & 0xffU);
	tr[3] = (uint8_t)((crc_u >> 24) & 0xffU);
	tr[4] = (uint8_t)(sz_u & 0xffU);
	tr[5] = (uint8_t)((sz_u >> 8) & 0xffU);
	tr[6] = (uint8_t)((sz_u >> 16) & 0xffU);
	tr[7] = (uint8_t)((sz_u >> 24) & 0xffU);
	return gz.decompress(uncomp_size, FileAccess::COMPRESSION_GZIP);
}

PackedStringArray ModFilesNative::files_in_zip(const Dictionary &p_files, const String &p_mod,
		const String &p_root, const String &p_dir) const {
	PackedStringArray out;
	const String prefix = p_root + p_dir.trim_suffix("/") + String("/");
	const int pref_len = prefix.length();
	const int root_len = p_root.length();
	const String mod_prefix = String("__") + p_mod + String("__/");
	const Array keys = p_files.keys();
	for (int i = 0; i < keys.size(); i++) {
		const String f = keys[i];
		if (f.begins_with(prefix) && f.length() > pref_len) {
			if (f.find("/", pref_len) < 0) {
				out.push_back(mod_prefix + f.substr(root_len));
			}
		}
	}
	return out;
}

PackedStringArray ModFilesNative::index_directory(const String &p_dir, bool p_recursive) const {
	PackedStringArray out;
	if (p_dir.is_empty()) {
		return out;
	}
	collect_dir_files(p_dir, String(), p_recursive, out);
	return out;
}

int ModFilesNative::compare_versions(const String &p_a, const String &p_b) const {
	const PackedStringArray pa = p_a.split(".");
	const PackedStringArray pb = p_b.split(".");
	const int n = std::max((int)pa.size(), (int)pb.size());
	for (int i = 0; i < n; i++) {
		const int64_t x = (i < pa.size() && pa[i].is_valid_int()) ? pa[i].to_int() : 0;
		const int64_t y = (i < pb.size() && pb[i].is_valid_int()) ? pb[i].to_int() : 0;
		if (x != y) {
			return x > y ? 1 : -1;
		}
	}
	return 0;
}

bool ModFilesNative::newer_version(const String &p_a, const String &p_b) const {
	const PackedStringArray pa = p_a.split(".");
	const PackedStringArray pb = p_b.split(".");
	const int n = std::max((int)pa.size(), (int)pb.size());
	for (int i = 0; i < n; i++) {
		const int64_t x = (i < pa.size()) ? pa[i].to_int() : 0;
		const int64_t y = (i < pb.size()) ? pb[i].to_int() : 0;
		if (x != y) {
			return x > y;
		}
	}
	return false;
}

String ModFilesNative::normalize_mod_path(const String &p_path) const {
	if (p_path.is_empty()) {
		return p_path;
	}
	String s = p_path.replace("\\", "/");
	while (s.contains("//")) {
		s = s.replace("//", "/");
	}
	const PackedStringArray parts = split_path(s);
	const String mod = parts[0];
	const String rest = parts[1];
	PackedStringArray segs = rest.split("/", false);
	std::vector<String> clean;
	clean.reserve((size_t)segs.size());
	for (int i = 0; i < segs.size(); i++) {
		const String &seg = segs[i];
		if (seg == ".") {
			continue;
		}
		if (seg == "..") {
			if (!clean.empty()) {
				clean.pop_back();
			}
			continue;
		}
		clean.push_back(seg);
	}
	String joined;
	for (size_t i = 0; i < clean.size(); i++) {
		if (i > 0) {
			joined += "/";
		}
		joined += clean[i];
	}
	if (!mod.is_empty()) {
		return String("__") + mod + String("__/") + joined;
	}
	return joined;
}

Dictionary ModFilesNative::merge_graphics_parts(const Array &p_parts) const {
	Dictionary icons;
	Dictionary looks;
	Dictionary tiles;
	Dictionary decor;
	Dictionary ents;
	Dictionary sprites;

	Dictionary out;
	out[sn_icons] = icons;
	out[sn_tiles] = tiles;
	out[sn_decor] = decor;
	out[sn_ents] = ents;
	out[sn_sprites] = sprites;
	out[sn_looks] = looks;

	for (int i = 0; i < p_parts.size(); i++) {
		const Variant &dv = p_parts[i];
		if (dv.get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary d = dv;
		// Both are {kind: {name: value}}, and a kind's names may lie in several parts.
		const StringName *by_kind[2] = { &sn_icons, &sn_looks };
		Dictionary *by_kind_out[2] = { &icons, &looks };
		for (int s = 0; s < 2; s++) {
			const Variant iv = d.get(*by_kind[s], Variant());
			if (iv.get_type() != Variant::DICTIONARY) {
				continue;
			}
			const Dictionary idict = iv;
			const Array kinds = idict.keys();
			for (int j = 0; j < kinds.size(); j++) {
				const Variant &kind = kinds[j];
				const Variant kv = idict[kind];
				if (kv.get_type() == Variant::DICTIONARY) {
					Dictionary target_kind;
					if (by_kind_out[s]->has(kind)) {
						set_dict(target_kind, (*by_kind_out[s])[kind]);
					} else {
						(*by_kind_out[s])[kind] = target_kind;
					}
					target_kind.merge((Dictionary)kv, true);
				}
			}
		}
		const StringName *secs[4] = { &sn_tiles, &sn_decor, &sn_ents, &sn_sprites };
		Dictionary *targets[4] = { &tiles, &decor, &ents, &sprites };
		for (int s = 0; s < 4; s++) {
			if (d.has(*secs[s])) {
				const Variant sv = d[*secs[s]];
				if (sv.get_type() == Variant::DICTIONARY) {
					targets[s]->merge((Dictionary)sv, true);
				}
			}
		}
	}
	return out;
}

Dictionary ModFilesNative::merge_prototype_paths(const Dictionary &p_base, const Dictionary &p_override,
		bool p_overwrite) const {
	return merge_dict_recursive(p_base, p_override, p_overwrite, this);
}

PackedByteArray ModFilesNative::tint_rgba_bytes(const PackedByteArray &p_data, const Color &p_tint) const {
	PackedByteArray out = p_data;
	const int64_t n = out.size();
	if (n <= 0) {
		return out;
	}
	const float k[4] = { p_tint.r, p_tint.g, p_tint.b, p_tint.a };
	uint8_t *w = out.ptrw();
	for (int64_t i = 0; i < n; i++) {
		const int v = (int)((float)w[i] * k[i & 3]);
		w[i] = (uint8_t)std::clamp(v, 0, 255);
	}
	return out;
}

bool ModFilesNative::tint_image(const Ref<Image> &p_img, const Color &p_tint) const {
	if (p_img.is_null() || p_img->is_empty()) {
		return false;
	}
	if (p_img->get_format() != Image::FORMAT_RGBA8) {
		p_img->convert(Image::FORMAT_RGBA8);
	}
	const int w = p_img->get_width();
	const int h = p_img->get_height();
	if (w <= 0 || h <= 0) {
		return false;
	}
	const PackedByteArray tinted = tint_rgba_bytes(p_img->get_data(), p_tint);
	if (tinted.size() != (int64_t)w * (int64_t)h * 4LL) {
		return false;
	}
	p_img->set_data(w, h, false, Image::FORMAT_RGBA8, tinted);
	return true;
}

double ModFilesNative::compute_density(const Array &p_layers, double p_base_px, double p_max_density) const {
	double px = p_base_px;
	for (int i = 0; i < p_layers.size(); i++) {
		const Variant &lv = p_layers[i];
		if (lv.get_type() != Variant::ARRAY) {
			continue;
		}
		const Array layer = lv;
		if (layer.size() > 5) {
			const double sc = (double)layer[5];
			if (sc > 0.0) {
				px = std::max(px, 32.0 / sc);
			}
		}
	}
	return std::min(px, p_max_density);
}

String ModFilesNative::dir_key(const Dictionary &p_rec, int p_direction) const {
	const int idx = posmod_i((int)std::llround((double)p_direction / 4.0), 4);
	switch (idx) {
		case 1:
			if (p_rec.has(sn_e) || p_rec.has(sn_ke)) {
				return "e";
			}
			break;
		case 2:
			if (p_rec.has(sn_s) || p_rec.has(sn_ks)) {
				return "s";
			}
			break;
		case 3:
			if (p_rec.has(sn_w) || p_rec.has(sn_kw)) {
				return "w";
			}
			break;
		default:
			break;
	}
	return "n";
}

Array ModFilesNative::frame_src(const Array &p_layer, const Dictionary &p_anim, int p_g) const {
	Array out;
	if (p_layer.size() < 5) {
		return out;
	}
	const Variant qv = p_anim.get(sn_q, Variant());
	const bool has_q = (qv.get_type() == Variant::ARRAY);
	const Array q_arr = has_q ? (Array)qv : Array();
	const int steps = has_q ? (int)q_arr.size() : std::max(1, (int)p_anim.get(sn_f, 1));
	const int total_steps = anim_steps(p_anim, sn_q, sn_f, sn_m);
	int i = posmod_i(p_g, total_steps);
	const String m = p_anim.get(sn_m, "");
	if (m == "forward-then-backward") {
		if (i >= steps) {
			i = total_steps - i;
		}
	} else if (m == "backward") {
		i = steps - 1 - i;
	}
	int frame = i;
	if (has_q && i >= 0 && i < q_arr.size()) {
		frame = (int)q_arr[i] - 1;
	}
	const int index = (int)p_anim.get(sn_o, 0) + frame;
	const int w = (int)p_layer[3];
	const int h = (int)p_layer[4];
	int line = (int)p_anim.get(sn_l, 0);

	const Variant fsv = p_anim.get(sn_fs, Variant());
	if (fsv.get_type() == Variant::ARRAY && !((Array)fsv).is_empty()) {
		const Array fs = fsv;
		if (line <= 0) {
			line = std::max(1, (int)p_anim.get(sn_f, 1));
		}
		const int per = std::max(1, line * std::max(1, (int)p_anim.get(sn_p, 1)));
		const int local = posmod_i(index, per);
		const int fs_idx = std::clamp(index / per, 0, (int)fs.size() - 1);
		out.push_back((String)fs[fs_idx]);
		out.push_back((local % line) * w);
		out.push_back((local / line) * h);
		return out;
	}

	const Variant stv = p_anim.get(sn_st, Variant());
	if (stv.get_type() == Variant::ARRAY && !((Array)stv).is_empty()) {
		const Array st_arr = stv;
		int local = index;
		for (int s = 0; s < st_arr.size(); s++) {
			if (st_arr[s].get_type() != Variant::ARRAY) {
				continue;
			}
			const Array st = st_arr[s];
			if (st.size() < 5) {
				continue;
			}
			const int across = std::max(1, (int)st[1]);
			const int count = across * std::max(1, (int)st[2]);
			if (local < count) {
				out.push_back((String)st[0]);
				out.push_back((int)st[3] + (local % across) * w);
				out.push_back((int)st[4] + (local / across) * h);
				return out;
			}
			local -= count;
		}
		const Variant &last_v = st_arr[st_arr.size() - 1];
		if (last_v.get_type() == Variant::ARRAY && ((Array)last_v).size() >= 5) {
			const Array last = last_v;
			out.push_back((String)last[0]);
			out.push_back((int)last[3]);
			out.push_back((int)last[4]);
			return out;
		}
	}

	const int ax = (int)p_anim.get(sn_x, 0);
	const int ay = (int)p_anim.get(sn_y, 0);
	out.push_back((String)p_layer[0]);
	if (line <= 0) {
		out.push_back(ax + index * w);
		out.push_back(ay);
	} else {
		out.push_back(ax + (index % line) * w);
		out.push_back(ay + (index / line) * h);
	}
	return out;
}

Dictionary ModFilesNative::plan_standin_layers(const Array &p_layers, const Array &p_work, bool p_with_anim,
		double p_max_px, double p_base_px, double p_max_density) const {
	Array combined = p_layers.duplicate();
	if (p_with_anim) {
		combined.append_array(p_work);
	}
	const double fine = compute_density(combined, p_base_px, p_max_density);
	double px = fine;
	const double max_px = std::max(1.0, p_max_px);

	Array placed;
	Vector2 lo(1e30f, 1e30f);
	Vector2 hi(-1e30f, -1e30f);

	for (int attempt = 0; attempt < 2; attempt++) {
		placed.clear();
		lo = Vector2(1e30f, 1e30f);
		hi = Vector2(-1e30f, -1e30f);
		for (int pass = 0; pass < 2; pass++) {
			const Array &src = (pass == 0) ? p_layers : p_work;
			if (pass == 1 && !p_with_anim) {
				continue;
			}
			const bool is_work = (pass == 1);
			for (int i = 0; i < src.size(); i++) {
				const Variant &lv = src[i];
				if (lv.get_type() != Variant::ARRAY) {
					continue;
				}
				const Array layer = lv;
				if (layer.size() < 8) {
					continue;
				}
				const double k = (double)layer[5] * px / 32.0;
				const int sw = std::max(1, (int)std::llround((double)layer[3] * k));
				const int sh = std::max(1, (int)std::llround((double)layer[4] * k));
				const Vector2i sz(sw, sh);
				const Vector2 at((float)((double)layer[6] * px) - (float)sw * 0.5f,
						(float)((double)layer[7] * px) - (float)sh * 0.5f);
				Array entry;
				entry.resize(4);
				entry[0] = layer;
				entry[1] = at;
				entry[2] = sz;
				entry[3] = is_work;
				placed.push_back(entry);
				lo = lo.min(at);
				hi = hi.max(at + Vector2((float)sw, (float)sh));
			}
		}
		const double extent = (double)std::max(hi.x - lo.x, hi.y - lo.y);
		if (placed.is_empty() || extent <= max_px) {
			break;
		}
		px = fine * max_px / std::max(extent, 1e-6);
	}

	Vector2i canvas_sz(1, 1);
	if (!placed.is_empty()) {
		const int w = std::max(1, std::min((int)std::ceil(hi.x - lo.x), (int)max_px));
		const int h = std::max(1, std::min((int)std::ceil(hi.y - lo.y), (int)max_px));
		canvas_sz = Vector2i(w, h);
	} else {
		lo = Vector2(0.0f, 0.0f);
		hi = Vector2(0.0f, 0.0f);
	}

	Dictionary out;
	out[sn_px] = px;
	out[sn_lo] = lo;
	out[sn_hi] = hi;
	out[sn_size] = canvas_sz;
	out[sn_placed] = placed;
	return out;
}

Dictionary ModFilesNative::pack_quad_spec(int p_width, int p_height, const Vector2 &p_centre, double p_px,
		double p_pitch_deg) const {
	const double px = std::max(p_px, 1e-4);
	const double pitch = p_pitch_deg * (PI_D / 180.0);
	const double sin_p = std::sin(pitch);
	const double cos_p = std::cos(pitch);
	const double safe_sin = std::fabs(sin_p) > 1e-5 ? sin_p : 1e-5;

	const double sx = (double)std::max(p_width, 1) / px;
	const double sy = (double)std::max(p_height, 1) / px;
	const Vector2 quad_size((float)sx, (float)(sy * sin_p));
	const Vector2 offset((float)(sx * 0.5 - (double)p_centre.x / px),
			(float)(((double)p_centre.y / px - sy * 0.5) * sin_p));
	const double bottom = (double)offset.y - (double)quad_size.y * 0.5;
	const float lift = (float)std::max(0.0, (0.02 - bottom * cos_p) / safe_sin);

	Dictionary out;
	out[sn_size] = quad_size;
	out[sn_center_offset] = Vector3(offset.x, offset.y, lift);
	out[sn_uv_rect] = Rect2(0.0f, 0.0f, 1.0f, 1.0f);
	return out;
}

Array ModFilesNative::pack_quad_uv_arrays(const Vector2 &p_size, const Vector3 &p_center_offset,
		const Rect2 &p_uv_rect) const {
	const float hx = p_size.x * 0.5f;
	const float hy = p_size.y * 0.5f;
	const Vector3 c = p_center_offset;

	PackedVector3Array verts;
	verts.resize(4);
	verts.set(0, c + Vector3(-hx, hy, 0.0f));
	verts.set(1, c + Vector3(hx, hy, 0.0f));
	verts.set(2, c + Vector3(hx, -hy, 0.0f));
	verts.set(3, c + Vector3(-hx, -hy, 0.0f));

	PackedVector3Array norms;
	norms.resize(4);
	for (int i = 0; i < 4; i++) {
		norms.set(i, Vector3(0.0f, 0.0f, 1.0f));
	}

	const float u0 = p_uv_rect.position.x;
	const float v0 = p_uv_rect.position.y;
	const float u1 = u0 + p_uv_rect.size.x;
	const float v1 = v0 + p_uv_rect.size.y;
	PackedVector2Array uvs;
	uvs.resize(4);
	uvs.set(0, Vector2(u0, v0));
	uvs.set(1, Vector2(u1, v0));
	uvs.set(2, Vector2(u1, v1));
	uvs.set(3, Vector2(u0, v1));

	PackedInt32Array indices;
	indices.resize(6);
	int32_t *iw = indices.ptrw();
	iw[0] = 0;
	iw[1] = 1;
	iw[2] = 2;
	iw[3] = 0;
	iw[4] = 2;
	iw[5] = 3;

	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = verts;
	arrays[Mesh::ARRAY_NORMAL] = norms;
	arrays[Mesh::ARRAY_TEX_UV] = uvs;
	arrays[Mesh::ARRAY_INDEX] = indices;
	return arrays;
}

PackedFloat32Array ModFilesNative::pack_standin_instances(const PackedVector2Array &p_positions,
		const PackedFloat32Array &p_lifts, const PackedByteArray &p_running, double p_pitch_deg) const {
	const int n = std::min({ (int)p_positions.size(), (int)p_lifts.size(), (int)p_running.size() });
	PackedFloat32Array out;
	if (n <= 0) {
		return out;
	}
	const float pitch_rad = (float)(-p_pitch_deg * (PI_D / 180.0));
	const Basis b(Vector3(1.0f, 0.0f, 0.0f), pitch_rad);
	const Vector2 *pos_p = p_positions.ptr();
	const float *lift_p = p_lifts.ptr();
	const uint8_t *run_p = p_running.ptr();

	constexpr int STRIDE = 16;
	out.resize((int64_t)n * STRIDE);
	float *w = out.ptrw();
	for (int i = 0; i < n; i++) {
		float *dst = w + (int64_t)i * STRIDE;
		const Vector2 &pos = pos_p[i];
		dst[0] = b.rows[0][0];
		dst[1] = b.rows[0][1];
		dst[2] = b.rows[0][2];
		dst[3] = pos.x;
		dst[4] = b.rows[1][0];
		dst[5] = b.rows[1][1];
		dst[6] = b.rows[1][2];
		dst[7] = lift_p[i];
		dst[8] = b.rows[2][0];
		dst[9] = b.rows[2][1];
		dst[10] = b.rows[2][2];
		dst[11] = pos.y;

		const uint32_t h = Variant(pos).hash();
		dst[12] = (run_p[i] != 0) ? 1.0f : 0.0f;
		dst[13] = (float)(h & 0xffffU) / 65536.0f;
		dst[14] = 0.0f;
		dst[15] = 1.0f;
	}
	return out;
}
