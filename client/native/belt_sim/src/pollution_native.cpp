// SPDX-License-Identifier: GPL-3.0-or-later
#include "pollution_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/templates/sort_array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/rect2i.hpp>
#include <godot_cpp/variant/vector2.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>

using namespace godot;

namespace {
// Godot's Math::move_toward (GDScript's move_toward), in doubles.
inline double move_toward_d(double from, double to, double delta) {
	return std::fabs(to - from) <= delta ? to : from + (to - from > 0.0 ? 1.0 : -1.0) * delta;
}
inline double clampd(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }
inline int floor_div(int a, int b) { return (int)std::floor((double)a / (double)b); }
const double SMOG_SHOWN = 0.5 / 255.0;
const double WEIGHTS[5] = { 0.12, 0.22, 0.32, 0.22, 0.12 };
} // namespace

Vector2 PollutionNative::levels(double p, double damage) {
	const double dying = p > damage ? clampd(std::log(p / damage) / std::log(BARE), 0.0, 1.0) : 0.0;
	double smog = 0.0;
	if (p > SMOG_FROM) {
		smog = clampd(std::log(p / SMOG_FROM) / std::log(SMOG_FULL / SMOG_FROM), 0.0, 1.0);
	}
	return Vector2((real_t)dying, (real_t)smog);
}

int PollutionNative::set_chunk(const Vector2i &c, double p, double damage) {
	const Vector2 level = levels(p, damage);
	if (p > 0.0 && level != Vector2()) {
		const bool was_shown = shown_.has(c);
		const Vector2 *prev = target_.getptr(c);
		const bool changed = prev == nullptr || *prev != level;
		raw_[c] = p;
		target_[c] = level;
		if (!was_shown) {
			shown_[c] = level;
			return REDRAW_NOW | DIRTY;
		}
		return changed ? (EASING | DIRTY) : 0;
	}
	if (target_.has(c) || raw_.has(c) || shown_.has(c)) {
		raw_.erase(c);
		target_.erase(c);
		return EASING | DIRTY;
	}
	return 0;
}

int PollutionNative::replace_live(int cx, int cy, int w, const Array &values, double damage) {
	target_.clear();
	raw_.clear();
	int flags = 0;
	const int64_t n = std::min<int64_t>(values.size(), (int64_t)w * w);
	for (int64_t i = 0; i < n; i++) {
		const double p = values[i];
		if (p > 0.0) {
			const Vector2i c(cx + (int)(i % w), cy + (int)(i / w));
			const Vector2 level = levels(p, damage);
			if (level != Vector2()) {
				raw_[c] = p;
				target_[c] = level;
				if (!shown_.has(c)) {
					shown_[c] = level;
					flags |= REDRAW_NOW;
				}
			}
		}
	}
	return flags;
}

int PollutionNative::live_square(int cx, int cy, int w, const Array &values, double damage) {
	int flags = 0;
	const int64_t n = std::min<int64_t>(values.size(), (int64_t)w * w);
	for (int64_t i = 0; i < n; i++) {
		const Vector2i c(cx + (int)(i % w), cy + (int)(i / w));
		const double p = values[i];
		flags |= set_chunk(c, p, damage);
	}
	return flags;
}

int PollutionNative::sparse(const Array &vals, const Rect2i &live, double damage) {
	int flags = 0;
	for (int64_t i = 0; i < vals.size() - 2; i += 3) {
		const Vector2i c((int)(int64_t)vals[i], (int)(int64_t)vals[i + 1]);
		if (live.has_point(c)) {
			continue;
		}
		const double p = vals[i + 2];
		flags |= set_chunk(c, p, damage);
	}
	return flags;
}

int PollutionNative::relevel(double damage) {
	int flags = 0;
	std::vector<Vector2i> keys;
	keys.reserve(raw_.size());
	for (const KeyValue<Vector2i, double> &e : raw_) {
		keys.push_back(e.key);
	}
	for (const Vector2i &c : keys) {
		const Vector2 lvl = levels(raw_[c], damage);
		if (lvl != Vector2()) {
			target_[c] = lvl;
			if (!shown_.has(c)) {
				shown_[c] = lvl;
				flags |= REDRAW_NOW;
			}
		} else {
			target_.erase(c);
			raw_.erase(c);
		}
	}
	return flags;
}

bool PollutionNative::clear_rects(const Rect2i &live, bool has_live, const Rect2i &focus) {
	std::vector<Vector2i> drop;
	for (const KeyValue<Vector2i, Vector2> &e : target_) {
		if ((has_live && live.has_point(e.key)) || focus.has_point(e.key)) {
			drop.push_back(e.key);
		}
	}
	for (const Vector2i &c : drop) {
		target_.erase(c);
		raw_.erase(c);
	}
	return !drop.empty();
}

namespace {
struct FartherFirst {
	Vector2i focus;
	bool operator()(const Vector2i &a, const Vector2i &b) const {
		return a.distance_squared_to(focus) > b.distance_squared_to(focus);
	}
};
} // namespace

void PollutionNative::trim(int max_chunks, const Vector2i &focus) {
	if ((int)target_.size() <= max_chunks) {
		return;
	}
	std::vector<Vector2i> keys;
	keys.reserve(target_.size());
	for (const KeyValue<Vector2i, Vector2> &e : target_) {
		keys.push_back(e.key);
	}
	SortArray<Vector2i, FartherFirst> sorter; // (the engine's sort_custom: same order for equal distances)
	sorter.compare.focus = focus;
	sorter.sort(keys.data(), (int64_t)keys.size());
	const int drop = (int)target_.size() - max_chunks;
	for (int i = 0; i < drop; i++) {
		target_.erase(keys[i]);
		raw_.erase(keys[i]);
	}
}

void PollutionNative::clear_levels() {
	raw_.clear();
	target_.clear();
	shown_.clear();
}

PackedByteArray PollutionNative::raw_bytes() const {
	PackedByteArray out;
	out.resize((int64_t)raw_.size() * 12);
	int64_t off = 0;
	for (const KeyValue<Vector2i, double> &e : raw_) {
		out.encode_s32(off, e.key.x);
		out.encode_s32(off + 4, e.key.y);
		out.encode_float(off + 8, e.value);
		off += 12;
	}
	return out;
}

int PollutionNative::put_loaded(const Vector2i &c, double p, double damage) {
	if (p > 0.0) {
		const Vector2 lvl = levels(p, damage);
		if (lvl != Vector2()) {
			raw_[c] = p;
			target_[c] = lvl;
			shown_[c] = lvl;
			return 1;
		}
	}
	return 0;
}

int PollutionNative::load_bytes(const PackedByteArray &buf, int count, double damage) {
	int kept = 0;
	for (int64_t i = 0; i < count && i * 12 + 12 <= buf.size(); i++) {
		const int64_t off = i * 12;
		const Vector2i c((int)buf.decode_s32(off), (int)buf.decode_s32(off + 4));
		kept += put_loaded(c, buf.decode_float(off + 8), damage);
	}
	return kept;
}

PackedFloat64Array PollutionNative::raw_snapshot() const {
	PackedFloat64Array out;
	out.resize((int64_t)raw_.size() * 3);
	double *w = out.ptrw();
	for (const KeyValue<Vector2i, double> &e : raw_) {
		*w++ = e.key.x;
		*w++ = e.key.y;
		*w++ = e.value;
	}
	return out;
}

void PollutionNative::restore_raw(const PackedFloat64Array &snap, double damage) {
	for (int64_t i = 0; i + 2 < snap.size(); i += 3) {
		put_loaded(Vector2i((int)snap[i], (int)snap[i + 1]), snap[i + 2], damage);
	}
}

Variant PollutionNative::shown_at(const Vector2i &c) const {
	const Vector2 *v = shown_.getptr(c);
	return v == nullptr ? Variant() : Variant(*v);
}

Dictionary PollutionNative::sample(const Vector2 &point) const {
	Dictionary out;
	if (shown_.is_empty()) {
		out["raw"] = 0.0;
		out["dying"] = 0.0;
		out["smog"] = 0.0;
		out["aloft"] = 0.0;
		return out;
	}
	const double gx = (double)point.x / 32.0 - 0.5;
	const double gy = (double)point.y / 32.0 - 0.5;
	const int ix = (int)std::floor(gx);
	const int iy = (int)std::floor(gy);
	const double fx = gx - (double)ix;
	const double fy = gy - (double)iy;
	const Vector2i c00(ix, iy), c10(ix + 1, iy), c01(ix, iy + 1), c11(ix + 1, iy + 1);
	auto shown_of = [this](const Vector2i &c) {
		const Vector2 *v = shown_.getptr(c);
		return v == nullptr ? Vector2() : *v;
	};
	auto raw_of = [this](const Vector2i &c) {
		const double *v = raw_.getptr(c);
		return v == nullptr ? 0.0 : *v;
	};
	const Vector2 va = shown_of(c00).lerp(shown_of(c10), (real_t)fx);
	const Vector2 vb = shown_of(c01).lerp(shown_of(c11), (real_t)fx);
	const Vector2 dying_smog = va.lerp(vb, (real_t)fy);
	auto lerpd = [](double a, double b, double t) { return a + (b - a) * t; };
	const double raw_val = lerpd(lerpd(raw_of(c00), raw_of(c10), fx), lerpd(raw_of(c01), raw_of(c11), fx), fy);
	const int cx = (int)std::round(gx);
	const int cy = (int)std::round(gy);
	double wsum = 0.0;
	for (int dy = -1; dy < 2; dy++) {
		for (int dx = -1; dx < 2; dx++) {
			const double w = (dx == 0 && dy == 0) ? 0.24 : ((dx == 0 || dy == 0) ? 0.12 : 0.07);
			wsum += (double)shown_of(Vector2i(cx + dx, cy + dy)).y * w;
		}
	}
	const double smog = clampd(dying_smog.y, 0.0, 1.0);
	const double aloft = clampd(std::max(smog * 0.85, wsum * 1.12), 0.0, 1.0);
	out["raw"] = raw_val;
	out["dying"] = clampd(dying_smog.x, 0.0, 1.0);
	out["smog"] = smog;
	out["aloft"] = aloft;
	return out;
}

bool PollutionNative::ease(double step) {
	for (const KeyValue<Vector2i, Vector2> &e : target_) {
		if (!shown_.has(e.key)) {
			shown_.insert(e.key, Vector2());
		}
	}
	bool moving = false;
	std::vector<Vector2i> drop;
	for (KeyValue<Vector2i, Vector2> &e : shown_) {
		const Vector2 now = e.value;
		const Vector2 *want_p = target_.getptr(e.key);
		const Vector2 want = want_p == nullptr ? Vector2() : *want_p;
		if (now == want) {
			if (want == Vector2()) {
				drop.push_back(e.key);
			}
			continue;
		}
		e.value = Vector2((real_t)move_toward_d(now.x, want.x, step), (real_t)move_toward_d(now.y, want.y, step));
		moving = true;
	}
	for (const Vector2i &c : drop) {
		shown_.erase(c);
	}
	return moving;
}

Dictionary PollutionNative::levels_dict(const String &which) const {
	Dictionary out;
	if (which == "raw") {
		for (const KeyValue<Vector2i, double> &e : raw_) {
			out[e.key] = e.value;
		}
	} else {
		const HashMap<Vector2i, Vector2> &m = which == "target" ? target_ : shown_;
		for (const KeyValue<Vector2i, Vector2> &e : m) {
			out[e.key] = e.value;
		}
	}
	return out;
}

void PollutionNative::set_levels(const Dictionary &target, const Dictionary &shown) {
	target_.clear();
	shown_.clear();
	const Array tk = target.keys();
	for (int64_t i = 0; i < tk.size(); i++) {
		target_[(Vector2i)tk[i]] = (Vector2)target[tk[i]];
	}
	const Array sk = shown.keys();
	for (int64_t i = 0; i < sk.size(); i++) {
		shown_[(Vector2i)sk[i]] = (Vector2)shown[sk[i]];
	}
}

Array PollutionNative::write(const Ref<Image> &image, const PackedByteArray &far_in,
		const Vector2i &origin, const Vector2i &far_origin, bool want_smog) {
	Array out;
	PackedByteArray far_cur = far_in;
	if (far_cur.size() != FAR_SIZE * FAR_SIZE) {
		far_cur.resize(FAR_SIZE * FAR_SIZE);
	}
	far_cur.fill(0);
	if (image.is_valid()) {
		image->fill(Color(0.0, 0.0, 0.0, 1.0));
	}
	if (want_smog) {
		local_grid_.assign(SIZE * SIZE, 0.0f);
		blur_tmp_.resize(SIZE * SIZE);
	}
	uint8_t *far = far_cur.ptrw();
	bool has_smog = false;
	int min_x = SIZE, min_y = SIZE, max_x = -1, max_y = -1;
	for (const KeyValue<Vector2i, Vector2> &e : shown_) {
		const Vector2i c = e.key;
		const Vector2 v = e.value;
		const int fx = floor_div(c.x - far_origin.x, FAR_CELL_CHUNKS);
		const int fy = floor_div(c.y - far_origin.y, FAR_CELL_CHUNKS);
		if (fx >= 0 && fx < FAR_SIZE && fy >= 0 && fy < FAR_SIZE) {
			const int b = (int)std::round(clampd(v.x, 0.0, 1.0) * 255.0);
			const int fidx = fy * FAR_SIZE + fx;
			if (b > far[fidx]) {
				far[fidx] = (uint8_t)b;
			}
		}
		const int lx = c.x - origin.x, ly = c.y - origin.y;
		if (lx >= 0 && lx < SIZE && ly >= 0 && ly < SIZE) {
			if (image.is_valid()) {
				image->set_pixel(lx, ly, Color(v.x, v.y, 0.0, 1.0));
			}
			if (want_smog) {
				local_grid_[ly * SIZE + lx] = v.y;
				if ((double)v.y >= SMOG_SHOWN) {
					has_smog = true;
					min_x = std::min(min_x, lx);
					min_y = std::min(min_y, ly);
					max_x = std::max(max_x, lx);
					max_y = std::max(max_y, ly);
				}
			}
		}
	}
	Array smoggy;
	Rect2i smog_bounds;
	if (has_smog) {
		const int bx0 = std::max(0, min_x - ALOFT_RADIUS);
		const int by0 = std::max(0, min_y - ALOFT_RADIUS);
		const int bx1 = std::min(SIZE - 1, max_x + ALOFT_RADIUS);
		const int by1 = std::min(SIZE - 1, max_y + ALOFT_RADIUS);
		for (int y = by0; y <= by1; y++) {
			const int row = y * SIZE;
			for (int x = bx0; x <= bx1; x++) {
				double hsum = 0.0;
				for (int k = -ALOFT_RADIUS; k <= ALOFT_RADIUS; k++) {
					const int sx = x + k;
					if (sx >= 0 && sx < SIZE) {
						hsum += WEIGHTS[k + ALOFT_RADIUS] * (double)local_grid_[row + sx];
					}
				}
				blur_tmp_[row + x] = (float)hsum;
			}
		}
		for (int y = by0; y <= by1; y++) {
			const int row = y * SIZE;
			for (int x = bx0; x <= bx1; x++) {
				double vsum = 0.0;
				for (int k = -ALOFT_RADIUS; k <= ALOFT_RADIUS; k++) {
					const int sy = y + k;
					if (sy >= by0 && sy <= by1) {
						vsum += WEIGHTS[k + ALOFT_RADIUS] * (double)blur_tmp_[sy * SIZE + x];
					}
				}
				const double local_g = local_grid_[row + x];
				const double aloft = clampd(std::max(local_g * 0.72, vsum * 1.18), 0.0, 1.0);
				if (local_g >= SMOG_SHOWN || aloft >= SMOG_SHOWN) {
					if (image.is_valid()) {
						Color col = image->get_pixel(x, y);
						col.b = (float)aloft;
						col.a = 1.0f;
						image->set_pixel(x, y, col);
					}
					const Vector2i c(origin.x + x, origin.y + y);
					smog_bounds = smoggy.is_empty() ? Rect2i(c, Vector2i(1, 1)) : smog_bounds.merge(Rect2i(c, Vector2i(1, 1)));
					smoggy.push_back(c);
				}
			}
		}
	}
	out.push_back(far_cur);
	out.push_back(smoggy);
	out.push_back(smog_bounds);
	return out;
}

void PollutionNative::_bind_methods() {
	ClassDB::bind_static_method("PollutionNative", D_METHOD("levels", "p", "damage"), &PollutionNative::levels);
	ClassDB::bind_method(D_METHOD("set_chunk", "c", "p", "damage"), &PollutionNative::set_chunk);
	ClassDB::bind_method(D_METHOD("replace_live", "cx", "cy", "w", "values", "damage"), &PollutionNative::replace_live);
	ClassDB::bind_method(D_METHOD("live_square", "cx", "cy", "w", "values", "damage"), &PollutionNative::live_square);
	ClassDB::bind_method(D_METHOD("sparse", "triples", "live", "damage"), &PollutionNative::sparse);
	ClassDB::bind_method(D_METHOD("relevel", "damage"), &PollutionNative::relevel);
	ClassDB::bind_method(D_METHOD("clear_rects", "live", "has_live", "focus"), &PollutionNative::clear_rects);
	ClassDB::bind_method(D_METHOD("trim", "max_chunks", "focus"), &PollutionNative::trim);
	ClassDB::bind_method(D_METHOD("clear_levels"), &PollutionNative::clear_levels);
	ClassDB::bind_method(D_METHOD("raw_bytes"), &PollutionNative::raw_bytes);
	ClassDB::bind_method(D_METHOD("load_bytes", "buf", "count", "damage"), &PollutionNative::load_bytes);
	ClassDB::bind_method(D_METHOD("raw_snapshot"), &PollutionNative::raw_snapshot);
	ClassDB::bind_method(D_METHOD("restore_raw", "snap", "damage"), &PollutionNative::restore_raw);
	ClassDB::bind_method(D_METHOD("raw_count"), &PollutionNative::raw_count);
	ClassDB::bind_method(D_METHOD("target_count"), &PollutionNative::target_count);
	ClassDB::bind_method(D_METHOD("shown_count"), &PollutionNative::shown_count);
	ClassDB::bind_method(D_METHOD("has_target", "c"), &PollutionNative::has_target);
	ClassDB::bind_method(D_METHOD("shown_at", "c"), &PollutionNative::shown_at);
	ClassDB::bind_method(D_METHOD("sample", "point"), &PollutionNative::sample);
	ClassDB::bind_method(D_METHOD("ease", "step"), &PollutionNative::ease);
	ClassDB::bind_method(D_METHOD("write", "image", "far_cur", "origin", "far_origin", "want_smog"), &PollutionNative::write);
	ClassDB::bind_method(D_METHOD("levels_dict", "which"), &PollutionNative::levels_dict);
	ClassDB::bind_method(D_METHOD("set_levels", "target", "shown"), &PollutionNative::set_levels);
}
