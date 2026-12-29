// SPDX-License-Identifier: GPL-3.0-or-later
// The check of a model's file before Godot's glTF reader gets it (client/scripts/world/model_file.gd whole()).
// tools/models/validate_pack.py Sound has the same rules for whoever makes a pack: change both.
#include "model_check_native.h"

#include <godot_cpp/classes/marshalls.hpp>
#include <godot_cpp/variant/array.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <unordered_map>
#include <vector>

using namespace godot;

namespace {

// Far over any real model: the largest in Zenith's packs draws 37,512 corners, takes 445,501 numbers, has 65
// nodes 11 deep and a clip of 35 s and 96 million steps.
constexpr int64_t MAX_DRAWN = 5000000; // corners, a mesh used twice counted twice
constexpr int64_t MAX_NUMBERS = 40000000; // read out of the file; the reader takes eight bytes for each at first
constexpr int64_t MAX_SHAPED = 5000000; // corners, counted for each shape of their mesh
constexpr int64_t MAX_PIXELS = 268435456; // of all pictures: 16 of 4096 x 4096
constexpr int64_t SCANS = 16; // of a picture, for which its pixels are counted once
constexpr int64_t A_PICTURE = 16777216; // pixels of one of 4096 x 4096
constexpr int64_t MAX_REDONE = 33554432; // pixels the reader makes anew, for each material of KHR_materials_pbrSpecularGlossiness
constexpr int64_t READ_BACK = 64; // times a picture the reader only fetches costs less than one it makes anew
constexpr int64_t A_FETCH = 131072; // the least each picture it fetches counts, however small: on a worker each waits for a frame
constexpr int64_t MAX_NODES = 2500; // and every other list of things with a name (NAMED), and the parts of all meshes
constexpr int64_t MAX_CLIPS = 500;
constexpr int64_t MAX_THINGS = 20000; // each other list
constexpr int MAX_DEPTH = 200; // of nodes under nodes: the reader calls itself for each
constexpr int64_t MAX_JOINTS = 10000; // of all skins, and again for each node that has one
constexpr int64_t COPIED_FREE = 4 << 20; // bytes of buffer views the reader may copy, beside
constexpr int64_t COPIED_TIMES = 4; // times the file, before each list gets a view of its own
constexpr double LONGEST_CLIP = 3600.0; // seconds
constexpr double CLIP_FPS = 30.0; // the reader makes a key of each frame, and looks through the clip's own for it
constexpr double STEPS_A_KEY = 500.0; // what making one costs beside that
constexpr double STEPS_A_SEARCH = 200.0; // for each part and node, to find who wears the material a pointer names
constexpr double MAX_STEPS = 4e9;
constexpr double MAX_KEYS = 8000000.0; // of all clips, as they are in the file or as the reader makes them

const char *const NAMED[] = { "nodes", "meshes", "primitives", "materials", "textures", "images", "skins", "cameras", "lights" };
// What each extension the reader acts on can take, and the rule for it:
//   EXT_texture_webp, KHR_texture_basisu       the picture's pixels, and what a KTX2 unpacks to: MAX_PIXELS
//   KHR_materials_pbrSpecularGlossiness        a picture made anew for each material, or fetched when it names
//                                              only one: MAX_REDONE, READ_BACK, A_FETCH
//   KHR_animation_pointer                      a track of keys, one for each shape, and a search for who wears a material:
//                                              MAX_STEPS, MAX_KEYS; its pointer: pointed()
//   KHR_lights_punctual                        a node: MAX_NODES, and each light named is there
//   GODOT_single_root                          nothing, and what is under the root: skins_sound()
//   KHR_materials_emissive_strength, KHR_materials_unlit, KHR_node_visibility, KHR_texture_transform
//                                              a number or two
// It acts on those below too, and there are no rules for them here.
const char *const UNCHECKED[] = { "OMI_collider", "OMI_physics_body", "OMI_physics_shape" };

/// A list of numbers in the file ("accessor").
struct Numbers {
	int64_t count = 0;
	int type = -1; // TYPES
	int component = 0;
	int buffer = -1; // -1: nothing but zeros
	int64_t at = 0; // in the buffer
	int64_t step = 0; // bytes from one to the next
	int64_t view = 0; // bytes of its buffer view
	bool sparse = false;
};

struct Type {
	const char *name;
	int width;
};
constexpr Type TYPES[] = { { "SCALAR", 1 }, { "VEC2", 2 }, { "VEC3", 3 }, { "VEC4", 4 }, { "MAT2", 4 }, { "MAT3", 9 }, { "MAT4", 16 } };
constexpr int SCALAR = 0;
constexpr int VEC2 = 1;
constexpr int VEC3 = 2;
constexpr int VEC4 = 3;
constexpr int MAT2 = 4;
constexpr int MAT3 = 5;
constexpr int MAT4 = 6;
constexpr int64_t NOT_WHOLE = -1;
constexpr int U8 = 5121;
constexpr int U16 = 5123;

/// What a clip of KHR_animation_pointer may change of a material ("/materials/3/...").
constexpr struct {
	const char *what;
	int type;
} OF_MATERIAL[] = {
	{ "alphaCutoff", SCALAR },
	{ "emissiveFactor", VEC3 },
	{ "extensions/KHR_materials_emissive_strength/emissiveStrength", SCALAR },
	{ "normalTexture/scale", SCALAR },
	{ "occlusionTexture/strength", SCALAR },
	{ "pbrMetallicRoughness/baseColorFactor", VEC4 },
	{ "pbrMetallicRoughness/metallicFactor", SCALAR },
	{ "pbrMetallicRoughness/roughnessFactor", SCALAR },
	{ "pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/offset", VEC2 },
	{ "pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/scale", VEC2 },
};

const char *const VISIBLE = "extensions/KHR_node_visibility/visible"; // and of a node

/// Bytes of a component type the reader knows, 0 for another.
int component_size(int64_t component) {
	switch (component) {
		case 5120:
		case U8:
			return 1;
		case 5122:
		case U16:
		case 5131:
			return 2;
		case 5124:
		case 5125:
		case 5126:
			return 4;
		case 5130:
		case 5134:
		case 5135:
			return 8;
		default:
			return 0;
	}
}

bool is_dict(const Variant &v) {
	return v.get_type() == Variant::DICTIONARY;
}

/// A whole number from 0 on, NOT_WHOLE for anything else; the reader's own are 32 bits.
int64_t whole(const Variant &v) {
	if (v.get_type() == Variant::INT) {
		const int64_t i = v;
		return i >= 0 && i <= INT32_MAX ? i : NOT_WHOLE;
	}
	if (v.get_type() == Variant::FLOAT) {
		const double d = v;
		return d >= 0.0 && d <= INT32_MAX && d == std::floor(d) ? static_cast<int64_t>(d) : NOT_WHOLE;
	}
	return NOT_WHOLE;
}

/// The object `d` has under `key`, an empty one when it has none.
Dictionary part(const Dictionary &d, const char *key) {
	const Variant v = d.get(key, Variant());
	return is_dict(v) ? Dictionary(v) : Dictionary();
}

int64_t whole_or(const Dictionary &d, const char *key, int64_t other) {
	return d.has(key) ? whole(d[key]) : other;
}

template <typename T>
T value_at(const uint8_t *p) {
	T v;
	std::memcpy(&v, p, sizeof(T));
	return v;
}

int64_t big_endian(const uint8_t *p, int bytes) {
	int64_t v = 0;
	for (int i = 0; i < bytes; i++) {
		v = v << 8 | p[i];
	}
	return v;
}

/// The pixels a JPEG says it has, more when it draws them over and over.
int64_t jpeg_pixels(const uint8_t *p, int64_t size) {
	int64_t scans = 0;
	for (int64_t i = 0; i + 1 < size; i++) {
		scans += p[i] == 0xFF && p[i + 1] == 0xDA ? 1 : 0;
	}
	for (int64_t at = 2; at + 9 < size;) {
		const int kind = p[at + 1];
		if (p[at] != 0xFF || kind == 0xFF || kind == 0 || kind == 1 || (kind >= 0xD0 && kind <= 0xD8)) {
			at += p[at] == 0xFF && kind != 0xFF ? 2 : 1;
			continue;
		}
		if (kind >= 0xC0 && kind <= 0xCF && kind != 0xC4 && kind != 0xC8 && kind != 0xCC) {
			return big_endian(p + at + 5, 2) * big_endian(p + at + 7, 2) * (1 + scans / SCANS);
		}
		at += 2 + big_endian(p + at + 2, 2);
	}
	return 0;
}

/// The pixels a KTX2 says it has, or its levels unpack to when that is more (four bytes count as one).
int64_t ktx_pixels(const uint8_t *p, int64_t size) {
	double all = value_at<uint32_t>(p + 20);
	for (const int more : { 24, 28, 32, 36 }) { // height, depth, layers, faces
		all *= std::max(1u, value_at<uint32_t>(p + more));
	}
	const int64_t levels = std::max(1u, value_at<uint32_t>(p + 40));
	if (80 + levels * 24 > size) {
		return 0;
	}
	double unpacked = 0.0;
	for (int64_t i = 0; i < levels; i++) {
		unpacked += static_cast<double>(value_at<uint64_t>(p + 80 + i * 24 + 16));
	}
	return static_cast<int64_t>(std::min(9e18, all > 0.0 ? std::max(all, unpacked / 4.0) : 0.0));
}

/// The pixels a picture (PNG, JPEG, WebP, KTX2) says it has, 0 when it is none of these.
int64_t pixels(const uint8_t *p, int64_t size) {
	if (size >= 26 && std::memcmp(p, "\x89PNG\r\n\x1a\n", 8) == 0) {
		return static_cast<int64_t>(std::min(9e18, static_cast<double>(big_endian(p + 16, 4)) * static_cast<double>(big_endian(p + 20, 4))));
	}
	if (size >= 2 && p[0] == 0xFF && p[1] == 0xD8) {
		return jpeg_pixels(p, size);
	}
	if (size >= 30 && std::memcmp(p, "RIFF", 4) == 0 && std::memcmp(p + 8, "WEBP", 4) == 0) {
		if (std::memcmp(p + 12, "VP8X", 4) == 0) {
			return static_cast<int64_t>((value_at<uint32_t>(p + 24) & 0xFFFFFF) + 1) * ((value_at<uint32_t>(p + 26) >> 8) + 1);
		}
		if (std::memcmp(p + 12, "VP8L", 4) == 0) {
			const uint32_t bits = value_at<uint32_t>(p + 21);
			return static_cast<int64_t>((bits & 0x3FFF) + 1) * ((bits >> 14 & 0x3FFF) + 1);
		}
		return std::memcmp(p + 12, "VP8 ", 4) == 0 ? static_cast<int64_t>(value_at<uint16_t>(p + 26) & 0x3FFF) * (value_at<uint16_t>(p + 28) & 0x3FFF) : 0;
	}
	return size >= 80 && std::memcmp(p, "\xabKTX 20\xbb\r\n\x1a\n", 12) == 0 ? ktx_pixels(p, size) : 0;
}

/// The model's parts, checked one after the other. Each `*_sound` is false with `why` set.
class Check {
public:
	String why;

	Check(const Dictionary &p_doc, const PackedByteArray &p_bytes, int64_t p_bin_at, int64_t p_bin_len) :
			doc(p_doc), file(p_bytes), bin_at(p_bin_at), bin_len(p_bin_len) {}

	bool sound() {
		return chunk_sound() && lists_sound() && buffers_sound() && pictures_sound() && materials_sound() && accessors_sound() && meshes_sound() && nodes_sound() && scenes_sound() && skins_sound() && clips_sound();
	}

	/// Whether the reader would copy the file many times over.
	bool to_split() const {
		return copied > file.size() * COPIED_TIMES + COPIED_FREE;
	}

	/// Whether a clip changes something that is there and isn't shown.
	bool to_leave_out() const {
		return !left_out.empty();
	}

	/// Whether a picture that nothing shows is of a kind the reader doesn't know.
	bool to_empty() const {
		return !unread.empty();
	}

	/// A sound model with those pictures without bytes: the reader reads every picture, and numbers these too.
	void empty(Dictionary &out) const {
		Array pictures = images.duplicate();
		for (const int i : unread) {
			Dictionary bare;
			bare["uri"] = "data:image/png;base64,";
			pictures[i] = bare;
		}
		out["images"] = pictures;
	}

	/// A sound model without the parts of clips that change what isn't shown.
	void leave_out(Dictionary &out) const {
		Array clips = animations.duplicate();
		for (const auto &left : left_out) {
			Dictionary clip = Dictionary(clips[left.first]).duplicate();
			const Array channels = clip["channels"];
			Array stay;
			for (int c = 0; c < channels.size(); c++) {
				if (!std::binary_search(left.second.begin(), left.second.end(), c)) {
					stay.push_back(channels[c]);
				}
			}
			clip["channels"] = stay;
			clips[left.first] = clip;
		}
		out["animations"] = clips;
	}

	/// A sound model with a buffer view of its own for each list.
	void split(Dictionary &out) const {
		Array own = views.duplicate();
		Array lists;
		for (int i = 0; i < accessors.size(); i++) {
			Dictionary a = Dictionary(accessors[i]).duplicate();
			const Numbers &n = numbers[i];
			if (n.buffer >= 0) {
				cut(a, n, own);
			}
			if (n.sparse) {
				Dictionary s = part(a, "sparse").duplicate();
				Dictionary where = part(s, "indices").duplicate();
				Dictionary what = part(s, "values").duplicate();
				cut(where, changed.at(i).first, own);
				cut(what, changed.at(i).second, own);
				s["indices"] = where;
				s["values"] = what;
				a["sparse"] = s;
			}
			lists.push_back(a);
		}
		out["bufferViews"] = own;
		out["accessors"] = lists;
	}

private:
	const Dictionary &doc;
	const PackedByteArray &file;
	const int64_t bin_at;
	const int64_t bin_len;
	Array nodes, meshes, materials, textures, images, accessors, views, scenes, skins, animations;
	std::vector<PackedByteArray> held; // buffers written out in the text
	std::vector<std::pair<const uint8_t *, int64_t>> buffers;
	std::vector<Numbers> numbers;
	std::vector<int64_t> picture_pixels;
	std::vector<bool> shown; // each picture: whether a texture names it
	std::vector<int> unread; // pictures of no known kind that none names
	std::vector<int64_t> mesh_corners;
	std::vector<int64_t> mesh_shapes;
	std::vector<int64_t> parent; // of each node, -1 for none
	std::unordered_map<int, std::pair<Numbers, Numbers>> changed; // a sparse list -> the places and the values written over it
	std::unordered_map<int, std::vector<int>> left_out; // a clip -> its channels that change what isn't shown
	int64_t taken = 0; // numbers read so far
	int64_t all_parts = 0; // of all meshes
	int64_t copied = 0; // bytes the reader copies: the whole view for each list it reads
	int64_t shaped = 0; // corners of shapes

	bool no(const String &p_why) {
		why = p_why;
		return false;
	}

	bool list_of(const Dictionary &d, const char *key, Array &into, bool of_dicts, const String &of = String()) {
		into = Array();
		if (!d.has(key)) {
			return true;
		}
		const Variant v = d[key];
		if (v.get_type() != Variant::ARRAY) {
			return no(of + String(key) + String(" isn't a list"));
		}
		into = v;
		if (of_dicts) {
			int64_t most = std::strcmp(key, "animations") == 0 ? MAX_CLIPS : MAX_THINGS;
			for (const char *named : NAMED) {
				most = std::strcmp(key, named) == 0 ? MAX_NODES : most;
			}
			if (into.size() > most) {
				return no(vformat("it has %d %s, at most %d", into.size(), key, most));
			}
			for (int i = 0; i < into.size(); i++) {
				if (!is_dict(into[i])) {
					return no(of + vformat("%s %d isn't an object", key, i));
				}
			}
		}
		return true;
	}

	/// The place in `list` that `v` names, -1 for none.
	static int64_t in(const Variant &v, const Array &list) {
		const int64_t i = whole(v);
		return i < list.size() ? i : NOT_WHOLE;
	}

	bool take(int64_t count) {
		taken += count;
		return taken <= MAX_NUMBERS ? true : no("it takes more numbers than any model needs");
	}

	/// The reader takes list `n`: its numbers, or the bytes it lies in (four count as one) when they are more.
	bool read(const Numbers &n) {
		copied += n.view;
		return take(std::max(n.count * TYPES[n.type].width, n.count * n.step / 4));
	}

	static int64_t each_of(int type, int component) {
		const int64_t size = component_size(component);
		// A matrix's columns start on multiples of 4.
		return type == MAT2 && size == 1 ? 8 : type == MAT3 && size <= 2 ? 12 * size
																		 : size * TYPES[type].width;
	}

	/// Gives the list `d` (an accessor, or a sparse one's places or values), which is `n`, a view that ends where it does.
	void cut(Dictionary &d, const Numbers &n, Array &own) const {
		Dictionary view = Dictionary(own[whole(d["bufferView"])]).duplicate();
		view["byteOffset"] = n.at;
		view["byteLength"] = n.step * (n.count - 1) + each_of(n.type, n.component);
		d["bufferView"] = own.size();
		d["byteOffset"] = 0;
		own.push_back(view);
	}

	bool chunk_sound() {
		if (bin_at >= 8 && bin_at <= file.size()) {
			const int64_t said = value_at<uint32_t>(file.ptr() + bin_at - 8);
			if (said > file.size() - bin_at) {
				return no("the file is cut short");
			}
		}
		return true;
	}

	bool lists_sound() {
		for (const char *key : { "extensionsUsed", "extensionsRequired" }) {
			Array words;
			if (!list_of(doc, key, words, false)) {
				return false;
			}
			for (const char *word : UNCHECKED) {
				if (words.has(word)) {
					return no(vformat("it uses %s, which isn't read", word));
				}
			}
		}
		return list_of(doc, "materials", materials, true) && list_of(doc, "textures", textures, true) && list_of(doc, "images", images, true) && list_of(doc, "bufferViews", views, true) && list_of(doc, "nodes", nodes, true) && list_of(doc, "meshes", meshes, true) && list_of(doc, "accessors", accessors, true) && list_of(doc, "scenes", scenes, true) && list_of(doc, "skins", skins, true) && list_of(doc, "animations", animations, true);
	}

	bool buffers_sound() {
		Array list;
		if (!list_of(doc, "buffers", list, true)) {
			return false;
		}
		held.reserve(list.size());
		for (int i = 0; i < list.size(); i++) {
			const Dictionary b = list[i];
			const uint8_t *data = nullptr;
			int64_t size = 0;
			if (b.has("uri")) {
				const String uri = b["uri"];
				const int64_t comma = uri.find(",");
				held.push_back(uri.begins_with("data:") && comma >= 0 ? Marshalls::get_singleton()->base64_to_raw(uri.substr(comma + 1)) : PackedByteArray());
				data = held.back().ptr();
				size = held.back().size();
			} else if (i == 0 && bin_at >= 0 && bin_at <= file.size()) {
				data = file.ptr() + bin_at;
				size = std::clamp<int64_t>(bin_len, 0, file.size() - bin_at);
			}
			buffers.push_back({ data, size });
		}
		return true;
	}

	/// What texture `t` names pictures by: itself, and the extensions that name one of a kind the reader knows.
	static std::array<Dictionary, 3> sources(const Dictionary &t) {
		const Dictionary more = part(t, "extensions");
		return { t, part(more, "EXT_texture_webp"), part(more, "KHR_texture_basisu") };
	}

	/// Counts picture `i`, whose bytes are given. One without any is left out by the reader.
	bool picture(int i, const uint8_t *data, int64_t size, int64_t &all) {
		picture_pixels[i] = std::min(pixels(data, size), MAX_PIXELS + 1);
		if (size > 0 && picture_pixels[i] <= 0) {
			if (shown[i]) {
				return no(vformat("picture %d isn't a PNG, JPEG, WebP or KTX2", i));
			}
			unread.push_back(i);
		}
		all += picture_pixels[i];
		return all <= MAX_PIXELS ? true : no(vformat("it has more than %d pictures of 4096 x 4096, or as many pixels in others", MAX_PIXELS / A_PICTURE));
	}

	/// The pictures inside the file, each counted however often its bytes are used.
	bool pictures_sound() {
		int64_t all = 0;
		picture_pixels.assign(images.size(), 0);
		shown.assign(images.size(), false);
		for (int t = 0; t < textures.size(); t++) {
			for (const Dictionary &from : sources(textures[t])) {
				const int64_t i = in(from.get("source", Variant()), images);
				if (i >= 0) {
					shown[i] = true;
				}
			}
		}
		for (int i = 0; i < images.size(); i++) {
			const Dictionary image = images[i];
			if (image.has("uri")) {
				const String uri = image["uri"];
				if (uri.begins_with("data:")) {
					const PackedByteArray data = Marshalls::get_singleton()->base64_to_raw(uri.substr(uri.find(",") + 1));
					if (!picture(i, data.ptr(), data.size(), all)) {
						return false;
					}
				}
			} else if (image.has("bufferView")) {
				const int64_t v = in(image["bufferView"], views);
				const Dictionary view = v < 0 ? Dictionary() : Dictionary(views[v]);
				const int64_t b = whole(view.get("buffer", Variant()));
				const int64_t start = whole_or(view, "byteOffset", 0);
				const int64_t length = whole(view.get("byteLength", Variant()));
				if (b < 0 || b >= static_cast<int64_t>(buffers.size()) || start < 0 || length < 0 || start + length > buffers[b].second) {
					return no(vformat("picture %d is outside the data", i));
				}
				if (!picture(i, buffers[b].first + start, length, all)) {
					return false;
				}
			} else {
				return no(vformat("picture %d has no data", i)); // the reader would number those after it anew
			}
		}
		return true;
	}

	/// The pixels of the picture `d` (what a material says of one) names, the largest when its texture has several. A
	/// place that is no whole number counts as the largest of all: the reader makes one of it.
	int64_t pixels_of(const Dictionary &d) const {
		const int64_t largest = picture_pixels.empty() ? 0 : *std::max_element(picture_pixels.begin(), picture_pixels.end());
		const int64_t t = in(d.get("index", Variant()), textures);
		if (t < 0) {
			return d.has("index") ? largest : 0;
		}
		int64_t most = 0;
		for (const Dictionary &from : sources(textures[t])) {
			const int64_t i = in(from.get("source", Variant()), images);
			most = std::max(most, i >= 0 ? picture_pixels[i] : from.has("source") ? largest : 0);
		}
		return most;
	}

	/// The one thing of a material that costs more than a number: the pictures the reader makes anew for it
	/// when it names both, and fetches from the graphics card when it names one.
	bool materials_sound() {
		int64_t redone = 0;
		for (int i = 0; i < materials.size(); i++) {
			const Dictionary d = part(part(materials[i], "extensions"), "KHR_materials_pbrSpecularGlossiness");
			const Dictionary colour = part(d, "diffuseTexture");
			const Dictionary shine = part(d, "specularGlossinessTexture");
			const int64_t of_colour = pixels_of(colour);
			const int64_t of_shine = pixels_of(shine);
			const int64_t most = std::max(of_colour, of_shine);
			const int64_t fetched = (of_colour > 0 ? 1 : 0) + (of_shine > 0 ? 1 : 0);
			redone += std::max(colour.has("index") && shine.has("index") ? most : most / READ_BACK, fetched * A_FETCH);
			if (redone > MAX_REDONE) {
				return no("its materials of KHR_materials_pbrSpecularGlossiness have more pixels than two pictures of 4096 x 4096");
			}
		}
		return true;
	}

	/// Where the list `d` lies, into `n`, whose count and kind are known: false when it isn't all in the file.
	bool place(const Dictionary &d, Numbers &n) const {
		const int64_t each = each_of(n.type, n.component);
		const int64_t v = in(d.get("bufferView", Variant()), views);
		const int64_t from = whole_or(d, "byteOffset", 0);
		if (v < 0 || from < 0) {
			return false;
		}
		const Dictionary view = views[v];
		const int64_t b = whole(view.get("buffer", Variant()));
		const int64_t start = whole_or(view, "byteOffset", 0);
		const int64_t length = whole(view.get("byteLength", Variant()));
		const int64_t stride = whole_or(view, "byteStride", 0);
		if (b < 0 || b >= static_cast<int64_t>(buffers.size()) || start < 0 || length < 0 || stride < 0 || stride > 252 || stride % 4 != 0) {
			return false;
		}
		n.buffer = static_cast<int>(b);
		n.at = start + from;
		n.step = std::max(each, stride);
		n.view = length;
		const int64_t end = from + n.step * (n.count - 1) + each;
		return end <= length && start + end <= buffers[b].second;
	}

	bool accessors_sound() {
		numbers.resize(accessors.size());
		for (int i = 0; i < accessors.size(); i++) {
			const Dictionary a = accessors[i];
			Numbers &n = numbers[i];
			n.count = whole(a.get("count", Variant()));
			const String type = a.get("type", String());
			for (int t = 0; t <= MAT4; t++) {
				if (type == TYPES[t].name) {
					n.type = t;
				}
			}
			const int64_t component = whole(a.get("componentType", Variant()));
			const int64_t size = component_size(component);
			if (n.count < 1 || n.type < 0 || size == 0) {
				return no(vformat("accessor %d says nothing that can be read", i));
			}
			n.component = static_cast<int>(component);
			if (a.has("bufferView") && !place(a, n)) {
				return no(vformat("accessor %d is outside the data", i));
			}
			if (a.has("sparse")) {
				n.sparse = true;
				const Dictionary s = part(a, "sparse");
				const Dictionary where = part(s, "indices");
				const Dictionary what = part(s, "values");
				const int64_t some = whole(s.get("count", Variant()));
				const int64_t kind = whole(where.get("componentType", Variant()));
				Numbers at;
				at.count = some;
				at.type = SCALAR;
				at.component = static_cast<int>(kind);
				Numbers of;
				of.count = some;
				of.type = n.type;
				of.component = n.component;
				if (some < 1 || some > n.count || (kind != U8 && kind != U16 && kind != 5125) || !place(where, at) || !place(what, of)) {
					return no(vformat("accessor %d is outside the data", i));
				}
				if (!read(at)) {
					return false;
				}
				changed[i] = { at, of };
				n.view += at.view + of.view;
				if (!within(at, n.count)) {
					return no(vformat("accessor %d changes what it doesn't have", i));
				}
			}
		}
		return true;
	}

	/// Whether each of a list of whole numbers is one of the first `end`.
	bool within(const Numbers &n, int64_t end) const {
		if (n.buffer < 0) {
			return end > 0;
		}
		const uint8_t *p = buffers[n.buffer].first + n.at;
		uint32_t most = 0;
		for (int64_t i = 0; i < n.count; i++, p += n.step) {
			most = std::max(most, n.component == U8 ? *p : n.component == U16 ? value_at<uint16_t>(p)
																			  : value_at<uint32_t>(p));
		}
		return most < end;
	}

	/// The list an attribute, a target or a clip names; null when there is none.
	const Numbers *named(const Dictionary &d, const String &key) const {
		const int64_t i = in(d.get(key, Variant()), accessors);
		return i < 0 ? nullptr : &numbers[i];
	}

	bool meshes_sound() {
		std::unordered_map<int64_t, int64_t> met; // a list of corners -> the fewest corners it was checked for
		for (int m = 0; m < meshes.size(); m++) {
			const String of = vformat("mesh %d: ", m);
			Array prims;
			if (!list_of(meshes[m], "primitives", prims, true, of)) {
				return false;
			}
			all_parts += prims.size();
			if (all_parts > MAX_NODES) {
				return no(vformat("its meshes have more than %d parts", MAX_NODES));
			}
			int64_t corners = 0;
			int64_t shapes = -1;
			for (int p = 0; p < prims.size(); p++) {
				const Dictionary prim = prims[p];
				const Dictionary att = part(prim, "attributes");
				const Numbers *spots = named(att, "POSITION");
				if (spots == nullptr || spots->type != VEC3) {
					return no(of + String("it has no corners"));
				}
				const int64_t count = spots->count;
				corners += count;
				if (!attributes_sound(att, count, of) || !targets_sound(prim, att, count, shapes, of)) {
					return false;
				}
				if (!prim.has("indices")) {
					continue;
				}
				const Numbers *list = named(prim, "indices");
				if (list == nullptr || list->type != SCALAR || list->sparse || (list->component != U8 && list->component != U16 && list->component != 5125)) {
					return no(of + String("its triangles can't be read"));
				}
				if (!read(*list)) {
					return false;
				}
				const int64_t key = whole(prim["indices"]);
				const auto was = met.find(key);
				if (was == met.end() || was->second > count) {
					if (!within(*list, count)) {
						return no(of + String("a triangle has a corner that isn't there"));
					}
					met[key] = count;
				}
			}
			mesh_corners.push_back(corners);
			mesh_shapes.push_back(std::max<int64_t>(shapes, 0));
		}
		return true;
	}

	/// The attributes Godot's reader takes, each as long as the corners and of its own kind.
	bool attributes_sound(const Dictionary &att, int64_t count, const String &of) {
		const Array names = att.keys();
		for (int i = 0; i < names.size(); i++) {
			const String name = names[i];
			int kind = VEC4;
			if (name == "POSITION" || name == "NORMAL") {
				kind = VEC3;
			} else if (name.begins_with("TEXCOORD_")) {
				kind = VEC2;
			} else if (name.length() == 8 && name.begins_with("_CUSTOM")) {
				kind = -1; // of any kind
			} else if (name != "TANGENT" && name != "COLOR_0" && name != "JOINTS_0" && name != "JOINTS_1" && name != "WEIGHTS_0" && name != "WEIGHTS_1") {
				continue; // not read
			}
			const Numbers *n = named(att, name);
			if (n == nullptr || n->count != count || (kind >= 0 && n->type != kind && !(name == "COLOR_0" && n->type == VEC3))) {
				return no(of + name + String(" doesn't fit its corners"));
			}
			if (name.begins_with("JOINTS_") && n->component != U8 && n->component != U16) {
				return no(of + name + String(" isn't a list of bones"));
			}
			if (!read(*n)) {
				return false;
			}
		}
		if (att.has("JOINTS_0") != att.has("WEIGHTS_0") || att.has("JOINTS_1") != att.has("WEIGHTS_1") || (att.has("JOINTS_1") && !att.has("JOINTS_0"))) {
			return no(of + String("bones without weights, or weights without bones"));
		}
		return true;
	}

	bool targets_sound(const Dictionary &prim, const Dictionary &att, int64_t count, int64_t &shapes, const String &of) {
		Array targets;
		if (!list_of(prim, "targets", targets, true, of)) {
			return false;
		}
		if (shapes >= 0 && shapes != targets.size()) {
			return no(of + String("its parts have different numbers of shapes"));
		}
		shapes = targets.size();
		shaped += shapes * count;
		if (shaped > MAX_SHAPED) {
			return no("its shapes have more corners than any model needs");
		}
		for (int t = 0; t < targets.size(); t++) {
			const Dictionary target = targets[t];
			for (const char *name : { "POSITION", "NORMAL", "TANGENT" }) {
				if (!target.has(name)) {
					continue;
				}
				const Numbers *n = named(target, name);
				if (n == nullptr || n->count != count || n->type != VEC3 || !att.has(name)) {
					return no(of + vformat("shape %d doesn't fit its corners", t));
				}
				copied += n->view;
			}
		}
		return true;
	}

	bool nodes_sound() {
		Array cameras;
		Array lights;
		if (!list_of(doc, "cameras", cameras, true) || !list_of(part(part(doc, "extensions"), "KHR_lights_punctual"), "lights", lights, true)) {
			return false;
		}
		parent.assign(nodes.size(), -1);
		std::vector<int64_t> level;
		std::vector<std::vector<int64_t>> under(nodes.size());
		int64_t drawn = 0;
		for (int i = 0; i < nodes.size(); i++) {
			const Dictionary n = nodes[i];
			const int64_t mesh = n.has("mesh") ? in(n["mesh"], meshes) : 0;
			const Dictionary lit = part(part(n, "extensions"), "KHR_lights_punctual");
			if (mesh < 0 || (lit.has("light") && in(lit["light"], lights) < 0) || (n.has("skin") && in(n["skin"], skins) < 0) || (n.has("camera") && in(n["camera"], cameras) < 0)) {
				return no(vformat("node %d has a part that isn't there", i));
			}
			if (n.has("mesh")) {
				drawn += mesh_corners[mesh];
				if (drawn > MAX_DRAWN) {
					return no(vformat("it draws more than %d corners", MAX_DRAWN));
				}
			}
			Array children;
			if (!list_of(n, "children", children, false, vformat("node %d: ", i))) {
				return false;
			}
			for (int c = 0; c < children.size(); c++) {
				const int64_t child = in(children[c], nodes);
				if (child < 0 || parent[child] >= 0) {
					return no(vformat("node %d is over one that isn't there, or has another parent", i));
				}
				parent[child] = i;
				under[i].push_back(child);
			}
		}
		// From the top down, each once: those under themselves are never met.
		for (int64_t i = 0; i < nodes.size(); i++) {
			if (parent[i] < 0) {
				level.push_back(i);
			}
		}
		int64_t met = 0;
		for (int depth = 0; depth < MAX_DEPTH && !level.empty(); depth++) {
			met += static_cast<int64_t>(level.size());
			std::vector<int64_t> next;
			for (const int64_t i : level) {
				next.insert(next.end(), under[i].begin(), under[i].end());
			}
			level.swap(next);
		}
		return met == nodes.size() ? true : no("its nodes are under themselves, or too many deep");
	}

	bool scenes_sound() {
		if (scenes.is_empty()) {
			return true;
		}
		const int64_t shown = doc.has("scene") ? in(doc["scene"], scenes) : 0;
		if (shown < 0) {
			return no("the scene it shows isn't there");
		}
		Array roots;
		if (!list_of(scenes[shown], "nodes", roots, false, "scene: ")) {
			return false;
		}
		std::vector<bool> listed(nodes.size(), false);
		for (int i = 0; i < roots.size(); i++) {
			const int64_t r = in(roots[i], nodes);
			if (r < 0 || parent[r] >= 0 || listed[r]) {
				return no("its scene lists a node that isn't there, or is in it already");
			}
			listed[r] = true;
		}
		return true;
	}

	/// Whether node `i` is somewhere below node 0.
	bool below_first(int64_t i) const {
		while (i > 0) {
			i = parent[i];
			if (i == 0) {
				return true;
			}
		}
		return false;
	}

	bool skins_sound() {
		// With this word node 0 is over everything: an object of its own, not a bone or a mesh on bones.
		const Variant words = doc.get("extensionsUsed", Variant());
		const bool from_first = words.get_type() == Variant::ARRAY && Array(words).has("GODOT_single_root");
		if (from_first && !skins.is_empty() && !nodes.is_empty() && Dictionary(nodes[0]).has("skin")) {
			return no("its single root is a mesh on bones");
		}
		int64_t all = 0;
		std::vector<int64_t> sizes;
		for (int s = 0; s < skins.size(); s++) {
			const Dictionary skin = skins[s];
			const String of = vformat("skin %d: ", s);
			Array joints;
			if (!list_of(skin, "joints", joints, false, of)) {
				return false;
			}
			std::vector<bool> listed(nodes.size(), false);
			for (int j = 0; j < joints.size(); j++) {
				const int64_t n = in(joints[j], nodes);
				if (n < 0 || listed[n]) {
					return no(of + String("a bone isn't there, or is in it twice"));
				}
				if (from_first && !below_first(n)) {
					return no(of + String("a bone isn't under the single root"));
				}
				listed[n] = true;
			}
			if (joints.is_empty() || (skin.has("skeleton") && in(skin["skeleton"], nodes) < 0)) {
				return no(of + String("it has no bones"));
			}
			if (skin.has("inverseBindMatrices")) {
				const Numbers *n = named(skin, "inverseBindMatrices");
				if (n == nullptr || n->type != MAT4 || n->count != joints.size()) {
					return no(of + String("its matrices don't fit its bones"));
				}
				if (!read(*n)) {
					return false;
				}
			}
			sizes.push_back(joints.size());
			all += joints.size();
		}
		for (int i = 0; i < nodes.size(); i++) {
			const Dictionary n = nodes[i];
			all += n.has("skin") ? sizes[whole(n["skin"])] : 0;
		}
		return all <= MAX_JOINTS ? true : no("it has more bones than any model needs");
	}

	/// What a clip changes: the type of its values, how many each key has (0: any) and the tracks it makes; type -1
	/// when it isn't there, UNSHOWN when Zenith doesn't show it.
	struct Moved {
		int type = -1;
		int64_t each = 1;
		int64_t tracks = 1;
		int64_t searched = 0; // parts and nodes
	};
	static constexpr int UNSHOWN = -2;
	static constexpr int64_t ANY = -2; // a node that isn't named, which moves nothing

	/// The part `path` of node `n`: its place, or the shapes of its mesh.
	Moved moved_by(const String &path, int64_t n) const {
		if (n < 0 && n != ANY) {
			return Moved();
		}
		if (path == "weights") {
			const int64_t shapes = n == ANY ? 0 : shapes_of(n);
			return n == ANY || shapes > 0 ? Moved{ SCALAR, shapes, std::max<int64_t>(shapes, 1) } : Moved();
		}
		return Moved{ path == "translation" || path == "scale" ? VEC3 : path == "rotation" ? VEC4
																						  : -1,
			1 };
	}

	int64_t shapes_of(int64_t n) const {
		const Dictionary node = nodes[n];
		return node.has("mesh") ? mesh_shapes[whole(node["mesh"])] : 0;
	}

	/// The place in a list that a piece of a pointer names: digits only, no 0 before them.
	static int64_t digits(const String &piece, int64_t end) {
		const int64_t i = piece.length() <= 9 ? piece.to_int() : NOT_WHOLE;
		return i >= 0 && i < end && String::num_int64(i) == piece ? i : NOT_WHOLE;
	}

	/// A clip of KHR_animation_pointer: "/nodes/3/rotation", "/nodes/3/weights/0", "/nodes/3/" and VISIBLE, or
	/// "/materials/3/" and one of OF_MATERIAL. What else is there (a camera, a light, a picture's place) is UNSHOWN.
	Moved pointed(const Dictionary &target) const {
		const String pointer = part(part(target, "extensions"), "KHR_animation_pointer").get("pointer", String());
		const PackedStringArray parts = pointer.split("/", true, 3); // "", the list, the place in it, the rest
		if (parts.size() != 4 || !parts[0].is_empty() || parts[3].is_empty()) {
			return Moved();
		}
		const String what = parts[3];
		const Variant list = doc.get(parts[1], Variant());
		const int64_t n = digits(parts[2], list.get_type() == Variant::ARRAY ? Array(list).size() : 0);
		if (parts[1] != "extensions" && n < 0) {
			return Moved();
		}
		if (parts[1] == "materials") {
			for (const auto &m : OF_MATERIAL) {
				if (what == m.what) {
					return Moved{ m.type, 1, 1, all_parts + nodes.size() };
				}
			}
		}
		if (parts[1] != "nodes") {
			return Moved{ UNSHOWN };
		}
		if (what == "matrix") {
			return Moved{ MAT4, 1, 3 };
		}
		if (what == VISIBLE) {
			return Moved{ SCALAR };
		}
		if (what.begins_with("weights/")) {
			return Moved{ digits(what.substr(8), shapes_of(n)) >= 0 ? SCALAR : -1, 1 };
		}
		const Moved moved = moved_by(what, n);
		return moved.type < 0 && what != "weights" ? Moved{ UNSHOWN } : moved;
	}

	bool clips_sound() {
		std::unordered_map<int64_t, double> ends; // a list of times -> the last
		double steps = 0.0;
		double made = 0.0;
		for (int a = 0; a < animations.size(); a++) {
			const Dictionary clip = animations[a];
			const String of = vformat("clip %d: ", a);
			Array samplers;
			Array channels;
			if (!list_of(clip, "samplers", samplers, true, of) || !list_of(clip, "channels", channels, true, of)) {
				return false;
			}
			double end = 0.0;
			double a_frame = 0.0;
			double tracks = 0.0;
			for (int c = 0; c < channels.size(); c++) {
				const Dictionary channel = channels[c];
				const int64_t s = in(channel.get("sampler", Variant()), samplers);
				if (s < 0 || !is_dict(channel.get("target", Variant()))) {
					return no(of + String("it moves with keys that aren't there"));
				}
				const Dictionary sampler = samplers[s];
				const Dictionary target = channel["target"];
				const Numbers *times = named(sampler, "input");
				const Numbers *values = named(sampler, "output");
				if (times == nullptr || values == nullptr || times->type != SCALAR || times->sparse) {
					return no(of + String("it moves with keys that aren't there"));
				}
				if (!read(*times) || !read(*values)) {
					return false;
				}
				const String path = target.get("path", String());
				const String between = sampler.get("interpolation", String());
				const Moved moved = path == "pointer" ? pointed(target) : moved_by(path, target.has("node") ? in(target["node"], nodes) : ANY);
				if (moved.type == UNSHOWN) {
					left_out[a].push_back(c);
					continue;
				}
				if (moved.type < 0) {
					return no(of + String("it moves something that isn't there"));
				}
				const int64_t keys = times->count * (between == "CUBICSPLINE" ? 3 : 1);
				if (between == "CATMULLROMSPLINE" || values->type != moved.type || (moved.each > 0 && values->count != keys * moved.each)) {
					return no(of + String("its keys don't fit their times"));
				}
				const int64_t key = whole(sampler["input"]);
				if (ends.find(key) == ends.end()) {
					ends[key] = last_time(*times);
				}
				if (ends[key] < 0.0) {
					return no(of + String("its times aren't in order from 0 on, or too long"));
				}
				end = std::max(end, ends[key]);
				a_frame += (STEPS_A_KEY + static_cast<double>(times->count)) * moved.tracks;
				steps += STEPS_A_SEARCH * static_cast<double>(moved.searched);
				tracks += moved.tracks;
				made += static_cast<double>(times->count) * moved.tracks;
			}
			steps += (end * CLIP_FPS + 2.0) * a_frame;
			made += (end * CLIP_FPS + 2.0) * tracks;
			if (steps > MAX_STEPS || made > MAX_KEYS) {
				return no("its clips take more keys than any model needs");
			}
		}
		return true;
	}

	/// The last of a clip's key times, -1 when they aren't times: numbers in order, from 0 on.
	double last_time(const Numbers &n) const {
		if (n.buffer < 0) {
			return 0.0;
		}
		if (n.component != 5126) {
			return -1.0;
		}
		const uint8_t *p = buffers[n.buffer].first + n.at;
		float last = 0.0f;
		for (int64_t i = 0; i < n.count; i++, p += n.step) {
			const float t = value_at<float>(p);
			if (!(t >= last && t <= LONGEST_CLIP)) { // what isn't a number fails too
				return -1.0;
			}
			last = t;
		}
		return last;
	}
};

} // namespace

namespace zenith {

Dictionary gltf_check(const Dictionary &doc, const PackedByteArray &bytes, int64_t bin_at, int64_t bin_len) {
	Check check(doc, bytes, bin_at, bin_len);
	Dictionary out;
	const bool sound = check.sound();
	out["problem"] = sound ? String() : check.why;
	if (sound && (check.to_split() || check.to_leave_out() || check.to_empty())) {
		Dictionary made = doc.duplicate();
		if (check.to_split()) {
			check.split(made);
		}
		if (check.to_leave_out()) {
			check.leave_out(made);
		}
		if (check.to_empty()) {
			check.empty(made);
		}
		out["doc"] = made;
	}
	return out;
}

} // namespace zenith
