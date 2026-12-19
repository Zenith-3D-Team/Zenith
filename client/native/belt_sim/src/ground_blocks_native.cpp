// SPDX-License-Identifier: GPL-3.0-or-later
#include "ground_blocks_native.h"

#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <thread>
#include <vector>

using namespace godot;

namespace {

constexpr uint64_t FNV_OFFSET = 1469598103934665603ULL;
constexpr uint64_t FNV_PRIME = 1099511628211ULL;
constexpr uint32_t OUTSIDE = 0xFFFFFFFFu;

inline uint64_t mix32(uint64_t h, uint32_t v) {
	for (int k = 0; k < 4; k++) {
		h ^= (v >> (k * 8)) & 0xFFu;
		h *= FNV_PRIME;
	}
	return h;
}

inline uint32_t bits_of(float f) {
	uint32_t u;
	std::memcpy(&u, &f, 4);
	return u;
}

inline int floori(double v) {
	return (int)std::floor(v);
}

inline double lerp_d(double from, double to, double weight) {
	return from + (to - from) * weight;
}

void take_field(GroundBlocksNative::Field &f, const PackedByteArray &data, int channels, Vector2 origin,
		double step, Vector2i size) {
	if (size.x <= 0 || size.y <= 0 || step <= 0.0 || channels < 1 || channels > 3
			|| data.size() < (int64_t)size.x * size.y * channels * 4) {
		f = GroundBlocksNative::Field();
		return;
	}
	f.data = data;
	f.channels = channels;
	f.ox = (double)origin.x;
	f.oz = (double)origin.y;
	f.step = step;
	f.sx = size.x;
	f.sz = size.y;
	f.ok = true;
}

bool field_grid_coords(const GroundBlocksNative::Field &f, double x, double z,
		int &x0, int &x1, int &z0, int &z1, double &fx, double &fz) {
	const double gx = (x - f.ox) / f.step - 0.5;
	const double gz = (z - f.oz) / f.step - 0.5;
	if (gx < -0.5 || gz < -0.5 || gx > (double)f.sx - 0.5 || gz > (double)f.sz - 0.5) {
		return false;
	}
	const int ix = floori(gx);
	const int iz = floori(gz);
	fx = gx - (double)ix;
	fz = gz - (double)iz;
	x0 = std::clamp(ix, 0, f.sx - 1);
	x1 = std::clamp(ix + 1, 0, f.sx - 1);
	z0 = std::clamp(iz, 0, f.sz - 1);
	z1 = std::clamp(iz + 1, 0, f.sz - 1);
	return true;
}

double sample_field_at(const GroundBlocksNative::Field &f, const float *d, double x, double z) {
	int x0, x1, z0, z1;
	double fx, fz;
	if (!field_grid_coords(f, x, z, x0, x1, z0, z1, fx, fz)) {
		return 0.0;
	}
	const int ch = f.channels;
	const float *r0 = d + (int64_t)z0 * f.sx * ch;
	const float *r1 = d + (int64_t)z1 * f.sx * ch;
	const double a = lerp_d((double)r0[(int64_t)x0 * ch], (double)r0[(int64_t)x1 * ch], fx);
	const double b = lerp_d((double)r1[(int64_t)x0 * ch], (double)r1[(int64_t)x1 * ch], fx);
	return lerp_d(a, b, fz);
}

Vector3 sample_field_at3(const GroundBlocksNative::Field &f, const float *d, double x, double z) {
	int x0, x1, z0, z1;
	double fx, fz;
	if (!field_grid_coords(f, x, z, x0, x1, z0, z1, fx, fz)) {
		return Vector3();
	}
	const int ch = f.channels;
	const float *t00 = d + ((int64_t)z0 * f.sx + x0) * ch;
	const float *t10 = d + ((int64_t)z0 * f.sx + x1) * ch;
	const float *t01 = d + ((int64_t)z1 * f.sx + x0) * ch;
	const float *t11 = d + ((int64_t)z1 * f.sx + x1) * ch;
	const double r = lerp_d(lerp_d((double)t00[0], (double)t10[0], fx),
			lerp_d((double)t01[0], (double)t11[0], fx), fz);
	const double g = (ch >= 2) ? lerp_d(lerp_d((double)t00[1], (double)t10[1], fx),
			lerp_d((double)t01[1], (double)t11[1], fx), fz) : r;
	const double b = (ch >= 3) ? lerp_d(lerp_d((double)t00[2], (double)t10[2], fx),
			lerp_d((double)t01[2], (double)t11[2], fx), fz) : 0.0;
	return Vector3((float)r, (float)g, (float)b);
}

// -2: not read yet; -1: from the command line; else the override.
std::atomic<int> g_override{ -1 };
std::atomic<int> g_from_args{ -2 };

int threads_from_args() {
	const int hw = (int)std::max(std::thread::hardware_concurrency(), 1u);
	int n = std::max(hw - 2, 1);
	OS *os = OS::get_singleton();
	if (os != nullptr) {
		const PackedStringArray args = os->get_cmdline_user_args();
		const String prefix = "--terrain-threads=";
		for (int64_t i = 0; i < args.size(); i++) {
			const String a = args[i];
			if (!a.begins_with(prefix)) {
				continue;
			}
			const String v = a.substr(prefix.length());
			if (v == "all") {
				n = hw;
			} else if (v.is_valid_int() && v.to_int() > 0) {
				n = (int)v.to_int();
			}
		}
	}
	return std::min(n, 8);
}

} // namespace

void GroundBlocksNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("version"), &GroundBlocksNative::version);
	ClassDB::bind_method(D_METHOD("build", "data", "channels", "size", "origin", "step", "block"),
			&GroundBlocksNative::build);
	ClassDB::bind_method(D_METHOD("build_par", "data", "channels", "size", "origin", "step", "block", "threads"),
			&GroundBlocksNative::build_par);
	ClassDB::bind_method(D_METHOD("diff", "a", "b"), &GroundBlocksNative::diff);
	ClassDB::bind_method(D_METHOD("set_field", "on", "data", "channels", "origin", "step", "size",
			"prev_data", "prev_channels", "prev_origin", "prev_step", "prev_size"),
			&GroundBlocksNative::set_field);
	ClassDB::bind_method(D_METHOD("clear_field"), &GroundBlocksNative::clear_field);
	ClassDB::bind_method(D_METHOD("sample_at", "x", "z", "mix"), &GroundBlocksNative::sample_at);
	ClassDB::bind_method(D_METHOD("sample_at3", "x", "z", "mix"), &GroundBlocksNative::sample_at3);
	ClassDB::bind_method(D_METHOD("sample_batch", "xs_zs", "mix"), &GroundBlocksNative::sample_batch);
	ClassDB::bind_method(D_METHOD("set_hill_threads", "n"), &GroundBlocksNative::set_hill_threads);
	ClassDB::bind_method(D_METHOD("get_hill_threads"), &GroundBlocksNative::get_hill_threads);
}

int GroundBlocksNative::hill_threads() {
	const int o = g_override.load();
	if (o > 0) {
		return std::min(o, 8);
	}
	int a = g_from_args.load();
	if (a < 0) {
		a = threads_from_args();
		g_from_args.store(a);
	}
	return a;
}

void GroundBlocksNative::set_hill_threads(int n) {
	g_override.store(n > 0 ? n : -1);
}

Dictionary GroundBlocksNative::build(const PackedByteArray &data, int channels, Vector2i size, Vector2 origin,
		double step, double block) const {
	return build_par(data, channels, size, origin, step, block, 1);
}

Dictionary GroundBlocksNative::build_par(const PackedByteArray &data, int channels, Vector2i size, Vector2 origin,
		double step, double block, int threads) const {
	Dictionary out;
	channels = std::clamp(channels, 1, 3);
	if (size.x <= 0 || size.y <= 0 || step <= 0.0 || block <= 0.0
			|| data.size() < (int64_t)size.x * size.y * channels * 4) {
		return out;
	}
	const float *f = reinterpret_cast<const float *>(data.ptr());
	const double ox = origin.x;
	const double oz = origin.y;
	const int bx0 = floori(ox / block);
	const int bz0 = floori(oz / block);
	const int bx1 = floori((ox + size.x * step) / block);
	const int bz1 = floori((oz + size.y * step) / block);
	const int nx = bx1 - bx0 + 1;
	const int nz = bz1 - bz0 + 1;
	PackedFloat32Array range;
	range.resize((int64_t)nx * nz * 2);
	PackedInt64Array hash;
	hash.resize((int64_t)nx * nz);
	float *rp = range.ptrw();
	int64_t *hp = hash.ptrw();
	// What lines a block's texels up with the world's: the same in two fields means the same texels.
	uint64_t head = FNV_OFFSET;
	head = mix32(head, bits_of((float)step));
	head = mix32(head, bits_of((float)(ox / step - std::floor(ox / step))));
	head = mix32(head, bits_of((float)(oz / step - std::floor(oz / step))));
	head = mix32(head, (uint32_t)channels);
	// Each block's range and hash read only the field and write only its own slot: rows of blocks split over
	// threads give the same grid as one thread, bit for bit.
	auto rows = [&](int bza, int bzb) {
	for (int bz = bza; bz < bzb; bz++) {
		const double z0 = (bz0 + bz) * block;
		const int j0 = floori((z0 - oz) / step - 0.5);
		const int j1 = floori((z0 + block - oz) / step - 0.5) + 1;
		for (int bx = 0; bx < nx; bx++) {
			const double x0 = (bx0 + bx) * block;
			const int i0 = floori((x0 - ox) / step - 0.5);
			const int i1 = floori((x0 + block - ox) / step - 0.5) + 1;
			uint64_t h = head;
			float lo = INFINITY;
			float hi = -INFINITY;
			bool outside = false;
			bool inside = false;
			for (int j = j0; j <= j1; j++) {
				const bool jin = j >= 0 && j < size.y;
				for (int i = i0; i <= i1; i++) {
					if (!jin || i < 0 || i >= size.x) {
						outside = true;
						for (int c = 0; c < channels; c++) {
							h = mix32(h, OUTSIDE);
						}
						continue;
					}
					inside = true;
					const float *t = f + ((int64_t)j * size.x + i) * channels;
					for (int c = 0; c < channels; c++) {
						h = mix32(h, bits_of(t[c]));
					}
					lo = std::min(lo, t[0]);
					hi = std::max(hi, t[0]);
					if (channels >= 2) {
						lo = std::min(lo, t[1]);
						hi = std::max(hi, t[1]);
					}
				}
			}
			const int64_t k = (int64_t)bz * nx + bx;
			if (!inside) {
				hp[k] = 0;
				rp[k * 2] = 0.0f;
				rp[k * 2 + 1] = 0.0f;
				continue;
			}
			if (outside) {
				lo = std::min(lo, 0.0f);
				hi = std::max(hi, 0.0f);
			}
			hp[k] = (int64_t)(h == 0 ? 1 : h);
			rp[k * 2] = lo;
			rp[k * 2 + 1] = hi;
		}
	}
	};
	// threads 0 or less: --terrain-threads' count (hill_threads); no more than the rows, nor than a thread a
	// 16,384 texels.
	if (threads <= 0) {
		threads = hill_threads();
	}
	threads = (int)std::min<int64_t>(threads, std::max<int64_t>((int64_t)size.x * size.y / 16384, 1));
	threads = std::clamp(threads, 1, std::min(nz, 8));
	if (threads <= 1) {
		rows(0, nz);
	} else {
		std::vector<std::thread> pool;
		for (int t = 1; t < threads; t++) {
			pool.emplace_back(rows, nz * t / threads, nz * (t + 1) / threads);
		}
		rows(0, nz / threads);  // the calling thread takes the first share
		for (std::thread &t : pool) {
			t.join();
		}
	}
	out["b0"] = Vector2i(bx0, bz0);
	out["n"] = Vector2i(nx, nz);
	out["range"] = range;
	out["hash"] = hash;
	return out;
}

PackedInt32Array GroundBlocksNative::diff(const Dictionary &a, const Dictionary &b) const {
	PackedInt32Array out;
	const bool ha = a.has("n");
	const bool hb = b.has("n");
	if (!ha && !hb) {
		return out;
	}
	const Vector2i a0 = ha ? (Vector2i)a["b0"] : Vector2i();
	const Vector2i an = ha ? (Vector2i)a["n"] : Vector2i();
	const Vector2i b0 = hb ? (Vector2i)b["b0"] : Vector2i();
	const Vector2i bn = hb ? (Vector2i)b["n"] : Vector2i();
	const PackedInt64Array ah = ha ? (PackedInt64Array)a["hash"] : PackedInt64Array();
	const PackedInt64Array bh = hb ? (PackedInt64Array)b["hash"] : PackedInt64Array();
	auto at = [](const PackedInt64Array &hs, Vector2i o, Vector2i n, int x, int y) -> int64_t {
		const int lx = x - o.x;
		const int ly = y - o.y;
		if (lx < 0 || ly < 0 || lx >= n.x || ly >= n.y) {
			return 0;
		}
		return hs[(int64_t)ly * n.x + lx];
	};
	int x0, y0, x1, y1;
	if (ha && hb) {
		x0 = std::min(a0.x, b0.x);
		y0 = std::min(a0.y, b0.y);
		x1 = std::max(a0.x + an.x, b0.x + bn.x);
		y1 = std::max(a0.y + an.y, b0.y + bn.y);
	} else if (ha) {
		x0 = a0.x;
		y0 = a0.y;
		x1 = a0.x + an.x;
		y1 = a0.y + an.y;
	} else {
		x0 = b0.x;
		y0 = b0.y;
		x1 = b0.x + bn.x;
		y1 = b0.y + bn.y;
	}
	for (int y = y0; y < y1; y++) {
		for (int x = x0; x < x1; x++) {
			if (at(ah, a0, an, x, y) != at(bh, b0, bn, x, y)) {
				out.push_back(x);
				out.push_back(y);
			}
		}
	}
	return out;
}

void GroundBlocksNative::set_field(bool on, const PackedByteArray &data, int channels, Vector2 origin,
		double step, Vector2i size, const PackedByteArray &prev_data, int prev_channels,
		Vector2 prev_origin, double prev_step, Vector2i prev_size) {
	if (!on) {
		clear_field();
		return;
	}
	take_field(field_, data, channels, origin, step, size);
	if (!field_.ok) {
		prev_ = Field();
		return;
	}
	take_field(prev_, prev_data, prev_channels, prev_origin, prev_step, prev_size);
}

void GroundBlocksNative::clear_field() {
	field_ = Field();
	prev_ = Field();
}

double GroundBlocksNative::sample_at(double x, double z, double mix) const {
	if (!field_.ok) {
		return 0.0;
	}
	double h = sample_field_at(field_, reinterpret_cast<const float *>(field_.data.ptr()), x, z);
	if (mix < 1.0) {
		const double p = prev_.ok
				? sample_field_at(prev_, reinterpret_cast<const float *>(prev_.data.ptr()), x, z)
				: 0.0;
		h = lerp_d(p, h, mix);
	}
	return h;
}

Vector3 GroundBlocksNative::sample_at3(double x, double z, double mix) const {
	if (!field_.ok) {
		return Vector3();
	}
	Vector3 g = sample_field_at3(field_, reinterpret_cast<const float *>(field_.data.ptr()), x, z);
	if (mix < 1.0) {
		const Vector3 p = prev_.ok
				? sample_field_at3(prev_, reinterpret_cast<const float *>(prev_.data.ptr()), x, z)
				: Vector3();
		g = p.lerp(g, (real_t)mix);
	}
	return g;
}

PackedFloat32Array GroundBlocksNative::sample_batch(const PackedFloat32Array &xs_zs, double mix) const {
	const int64_t n = xs_zs.size() / 2;
	PackedFloat32Array out;
	if (n <= 0) {
		return out;
	}
	out.resize(n);
	float *w = out.ptrw();
	if (!field_.ok) {
		std::memset(w, 0, (size_t)n * sizeof(float));
		return out;
	}
	const float *in = xs_zs.ptr();
	const float *fd = reinterpret_cast<const float *>(field_.data.ptr());
	const float *pd = prev_.ok ? reinterpret_cast<const float *>(prev_.data.ptr()) : nullptr;
	const bool do_mix = mix < 1.0;
	for (int64_t i = 0; i < n; i++) {
		const double x = (double)in[i * 2];
		const double z = (double)in[i * 2 + 1];
		double h = sample_field_at(field_, fd, x, z);
		if (do_mix) {
			const double p = pd != nullptr ? sample_field_at(prev_, pd, x, z) : 0.0;
			h = lerp_d(p, h, mix);
		}
		w[i] = (float)h;
	}
	return out;
}
