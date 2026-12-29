// See script_draw_native.h. GPL-3.0, like the rest of Zenith.
#include "script_draw_native.h"

#include <algorithm>
#include <cmath>

#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

namespace {

constexpr int KIND_LINE = 2;
constexpr int KIND_CIRCLE = 3;
constexpr int KIND_RECTANGLE = 4;
constexpr int FLAG_GROUND = 2;
constexpr int FLAG_FILLED = 4;
constexpr float Y_OVER = 0.03f;
constexpr float Y_GROUND = 0.02f;
constexpr float THINNEST = 1.0f / 32.0f; // one of Factorio's pixels
constexpr float PIECE = 1.0f; // tiles: the longest piece, so it follows hills
constexpr int MOST_PIECES = 256; // along one edge or round one circle
constexpr float LARGEST = 1000.0f; // tiles
constexpr int MOST_VERTICES = 600000; // a mod's huge fills stop here

struct Out {
	PackedVector3Array verts;
	PackedColorArray colors;
	float y = Y_OVER;
	Color color;

	void tri(const Vector2 &a, const Vector2 &b, const Vector2 &c) {
		if (verts.size() >= MOST_VERTICES) {
			return;
		}
		verts.push_back(Vector3(a.x, y, a.y));
		verts.push_back(Vector3(b.x, y, b.y));
		verts.push_back(Vector3(c.x, y, c.y));
		colors.push_back(color);
		colors.push_back(color);
		colors.push_back(color);
	}

	void quad(const Vector2 &a, const Vector2 &b, const Vector2 &c, const Vector2 &d) {
		tri(a, b, c);
		tri(a, c, d);
	}

	Array arrays() const {
		Array out;
		if (verts.is_empty()) {
			return out;
		}
		out.resize(Mesh::ARRAY_MAX);
		out[Mesh::ARRAY_VERTEX] = verts;
		out[Mesh::ARRAY_COLOR] = colors;
		return out;
	}
};

int pieces(float length) {
	return std::clamp(int(std::ceil(length / PIECE)), 1, MOST_PIECES);
}

// A straight band of width `w` from `a` to `b`, in pieces.
void band(Out &out, const Vector2 &a, const Vector2 &b, float w) {
	const Vector2 along = b - a;
	const float length = along.length();
	if (!(length > 1e-4f) || length > LARGEST) {
		return;
	}
	const Vector2 side = Vector2(-along.y, along.x) * (w * 0.5f / length);
	const int n = pieces(length);
	for (int i = 0; i < n; i++) {
		const Vector2 p = a + along * (float(i) / n);
		const Vector2 q = a + along * (float(i + 1) / n);
		out.quad(p + side, q + side, q - side, p - side);
	}
}

// `dash` on, `gap` off, starting `offset` into the pattern (all tiles).
void dashed(Out &out, const Vector2 &a, const Vector2 &b, float w, float gap, float dash, float offset) {
	const float length = (b - a).length();
	const float period = gap + dash;
	if (!(gap > 0.0f && dash > 0.0f) || !(length > 1e-4f) || length > LARGEST || length / period > 2000.0f) {
		band(out, a, b, w);
		return;
	}
	const Vector2 dir = (b - a) / length;
	for (float t = std::fmod(offset, period) - period; t < length; t += period) {
		const float from = std::max(t, 0.0f);
		const float to = std::min(t + dash, length);
		if (to > from) {
			band(out, a + dir * from, a + dir * to, w);
		}
	}
}

// The ring between the radii `inner` and `outer` (inner 0: a disc), cut also outwards for hills.
void ring(Out &out, const Vector2 &c, float inner, float outer) {
	if (!(outer > 0.0f) || outer > LARGEST) {
		return;
	}
	const int around = std::clamp(int(std::ceil(outer * 8.0f)), 24, MOST_PIECES);
	const int outwards = pieces(outer - inner);
	for (int j = 0; j < outwards; j++) {
		const float r0 = inner + (outer - inner) * float(j) / outwards;
		const float r1 = inner + (outer - inner) * float(j + 1) / outwards;
		for (int i = 0; i < around; i++) {
			const float a0 = float(Math_TAU) * i / around;
			const float a1 = float(Math_TAU) * (i + 1) / around;
			const Vector2 u(std::cos(a0), std::sin(a0));
			const Vector2 v(std::cos(a1), std::sin(a1));
			if (r0 > 0.0f) {
				out.quad(c + u * r0, c + u * r1, c + v * r1, c + v * r0);
			} else {
				out.tri(c, c + u * r1, c + v * r1);
			}
		}
	}
}

void area(Out &out, const Vector2 &a, const Vector2 &b) {
	const Vector2 low(std::min(a.x, b.x), std::min(a.y, b.y));
	const Vector2 size = Vector2(std::max(a.x, b.x), std::max(a.y, b.y)) - low;
	if (size.x > LARGEST || size.y > LARGEST) {
		return;
	}
	const int nx = pieces(size.x);
	const int ny = pieces(size.y);
	for (int i = 0; i < nx; i++) {
		for (int j = 0; j < ny; j++) {
			const Vector2 p = low + Vector2(size.x * i / nx, size.y * j / ny);
			const Vector2 q = low + Vector2(size.x * (i + 1) / nx, size.y * (j + 1) / ny);
			out.quad(p, Vector2(q.x, p.y), q, Vector2(p.x, q.y));
		}
	}
}

// Factorio's colours for drawings are premultiplied by alpha; the mesh's are linear.
Color colour_of(const Array &rec) {
	const float a = std::clamp(float(double(rec[6]) / 255.0), 0.0f, 1.0f);
	float rgb[3];
	for (int i = 0; i < 3; i++) {
		const float v = float(double(rec[3 + i]) / 255.0);
		rgb[i] = a > 0.0f ? std::min(v / a, 1.0f) : v;
	}
	const Color linear = Color(rgb[0], rgb[1], rgb[2]).srgb_to_linear();
	return Color(linear.r, linear.g, linear.b, a);
}

float tiles(const Variant &v) {
	return float(double(v) / 256.0);
}

// A point's place in the record: unit, x, y from `i`.
Vector2 place(const Array &rec, int i) {
	return Vector2(tiles(rec[i + 1]), tiles(rec[i + 2]));
}

} // namespace

Array ScriptDrawNative::build(const Array &records) const {
	Out over;
	Out ground;
	ground.y = Y_GROUND;
	for (int n = 0; n < records.size(); n++) {
		const Variant item = records[n];
		if (item.get_type() != Variant::ARRAY) {
			continue;
		}
		const Array rec = item;
		if (rec.size() < 13) {
			continue;
		}
		const int kind = int(double(rec[1]));
		const int flags = int(double(rec[2]));
		Out &out = (flags & FLAG_GROUND) ? ground : over;
		out.color = colour_of(rec);
		if (kind == KIND_CIRCLE) {
			const Vector2 c = place(rec, 8);
			const float r = tiles(rec[11]);
			const float w = std::max(tiles(rec[12]), THINNEST);
			if (flags & FLAG_FILLED) {
				ring(out, c, 0.0f, r);
			} else {
				ring(out, c, std::max(r - w * 0.5f, 0.0f), r + w * 0.5f);
			}
		} else if (kind == KIND_RECTANGLE && rec.size() >= 15) {
			const Vector2 a = place(rec, 8);
			const Vector2 b = place(rec, 11);
			if (flags & FLAG_FILLED) {
				area(out, a, b);
			} else {
				const float w = std::max(tiles(rec[14]), THINNEST);
				const Vector2 low(std::min(a.x, b.x), std::min(a.y, b.y));
				const Vector2 high(std::max(a.x, b.x), std::max(a.y, b.y));
				const float h = w * 0.5f;
				// (The top and bottom take the corners, the sides fit between: no doubled colour.)
				band(out, Vector2(low.x - h, low.y), Vector2(high.x + h, low.y), w);
				band(out, Vector2(low.x - h, high.y), Vector2(high.x + h, high.y), w);
				band(out, Vector2(low.x, low.y + h), Vector2(low.x, high.y - h), w);
				band(out, Vector2(high.x, low.y + h), Vector2(high.x, high.y - h), w);
			}
		} else if (kind == KIND_LINE && rec.size() >= 18) {
			dashed(out, place(rec, 8), place(rec, 11), std::max(tiles(rec[14]), THINNEST), tiles(rec[15]), tiles(rec[16]),
					tiles(rec[17]));
		}
	}
	Array result;
	result.push_back(over.arrays());
	result.push_back(ground.arrays());
	return result;
}

void ScriptDrawNative::follow(Object *movers, const PackedInt64Array &units, const PackedVector3Array &bases,
		const Array &nodes) const {
	if (movers == nullptr) {
		return;
	}
	const int n = std::min<int>(std::min<int>(units.size(), bases.size()), nodes.size());
	for (int i = 0; i < n; i++) {
		Object *held = nodes[i];
		Node3D *node = Object::cast_to<Node3D>(held);
		if (node == nullptr) {
			continue;
		}
		const Variant at = movers->call("position_of", units[i]);
		if (at.get_type() == Variant::VECTOR3) {
			const Vector3 now = at;
			node->set_position(now - bases[i]);
		}
	}
}

void ScriptDrawNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "records"), &ScriptDrawNative::build);
	ClassDB::bind_method(D_METHOD("follow", "movers", "units", "bases", "nodes"), &ScriptDrawNative::follow);
}

} // namespace godot
