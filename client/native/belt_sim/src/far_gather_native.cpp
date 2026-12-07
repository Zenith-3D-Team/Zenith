// FarGatherNative: see far_gather_native.h. GPL-3.0, like the rest of Zenith.
#include "far_gather_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/transform3d.hpp>

#include <chrono>
#include <vector>

using namespace godot;

void FarGatherNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_input", "mesh_count", "base_ids", "base_xf", "part_start", "part_ids", "part_upright"),
			&FarGatherNative::set_input);
	ClassDB::bind_method(D_METHOD("run"), &FarGatherNative::run);
	ClassDB::bind_method(D_METHOD("order"), &FarGatherNative::order);
	ClassDB::bind_method(D_METHOD("groups"), &FarGatherNative::groups);
	ClassDB::bind_method(D_METHOD("shared"), &FarGatherNative::shared);
	ClassDB::bind_method(D_METHOD("added"), &FarGatherNative::added);
	ClassDB::bind_method(D_METHOD("usec"), &FarGatherNative::usec);
	ClassDB::bind_method(D_METHOD("clear"), &FarGatherNative::clear);
}

void FarGatherNative::set_input(int mesh_count, const PackedInt32Array &base_ids, const Array &base_xf,
		const PackedInt32Array &part_start, const PackedInt32Array &part_ids, const PackedByteArray &part_upright) {
	_mesh_count = mesh_count > 0 ? mesh_count : 0;
	_base_ids = base_ids;
	_base_xf = base_xf;
	_part_start = part_start;
	_part_ids = part_ids;
	_part_upright = part_upright;
	_order = PackedInt32Array();
	_groups = Array();
	_shared = PackedByteArray();
	_added = 0;
	_usec = 0;
}

namespace {

struct Group {
	bool used = false;
	bool shared = false; // `src` is the input's own Array, nothing added to it yet
	Array src;
	std::vector<Transform3D> own;
};

} // namespace

void FarGatherNative::run() {
	const auto t0 = std::chrono::steady_clock::now();
	std::vector<Group> g((size_t)_mesh_count);
	std::vector<int32_t> order;
	int64_t added = 0;
	auto valid = [&](int32_t id) { return id >= 0 && id < _mesh_count; };
	// far_chunks.gd _add(): a new group, or a shared one copied before its first addition.
	auto add = [&](int32_t id, const Transform3D &x) {
		Group &e = g[(size_t)id];
		if (!e.used) {
			e.used = true;
			order.push_back(id);
		} else if (e.shared) {
			const int64_t n = e.src.size();
			e.own.reserve((size_t)n + 1);
			// (read through a const reference: the non-const operator[] would copy a buffer main shares)
			const Array &src = e.src;
			for (int64_t k = 0; k < n; k++) {
				e.own.push_back(src[k]);
			}
			e.src = Array();
			e.shared = false;
		}
		e.own.push_back(x);
		added++;
	};
	std::vector<Transform3D> xs;
	// The inputs read through const references only (no copy-on-write on buffers main still shares).
	const PackedInt32Array &base_ids = _base_ids;
	const Array &base_xf = _base_xf;
	const PackedInt32Array &part_start = _part_start;
	const PackedInt32Array &part_ids = _part_ids;
	const PackedByteArray &part_upright = _part_upright;
	const int64_t n_bases = base_ids.size();
	for (int64_t i = 0; i < n_bases && i < base_xf.size(); i++) {
		const int32_t id = base_ids[i];
		if (!valid(id)) {
			continue;
		}
		const Array src = base_xf[i];
		const int64_t n = src.size();
		xs.resize((size_t)n);
		for (int64_t k = 0; k < n; k++) {
			xs[(size_t)k] = src[k];
		}
		Group &e = g[(size_t)id];
		if (e.used) {
			for (const Transform3D &x : xs) {
				add(id, x);
			}
		} else {
			// (fill_from_lists: groups[mesh] = xforms, shared until something is added)
			e.used = true;
			e.shared = true;
			e.src = src;
			order.push_back(id);
		}
		if (i + 1 >= part_start.size()) {
			continue;
		}
		const int32_t p0 = part_start[i];
		const int32_t p1 = part_start[i + 1];
		for (int32_t p = p0; p < p1 && p < part_ids.size(); p++) {
			const int32_t pid = part_ids[p];
			if (!valid(pid)) {
				continue;
			}
			const bool upright = p < part_upright.size() && part_upright[p] != 0;
			for (const Transform3D &x : xs) {
				add(pid, upright ? Transform3D(Basis(), x.origin) : x);
			}
		}
	}
	Array out;
	out.resize((int64_t)order.size());
	PackedByteArray sh;
	sh.resize((int64_t)order.size());
	PackedInt32Array ids;
	ids.resize((int64_t)order.size());
	for (size_t j = 0; j < order.size(); j++) {
		Group &e = g[(size_t)order[j]];
		ids.set((int64_t)j, order[j]);
		if (e.shared) {
			out[(int64_t)j] = e.src;
			sh.set((int64_t)j, 1);
		} else {
			Array a;
			a.resize((int64_t)e.own.size());
			for (size_t k = 0; k < e.own.size(); k++) {
				a[(int64_t)k] = e.own[k];
			}
			out[(int64_t)j] = a;
			sh.set((int64_t)j, 0);
		}
	}
	_order = ids;
	_groups = out;
	_shared = sh;
	_added = added;
	_usec = (int64_t)std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t0).count();
}

void FarGatherNative::clear() {
	_base_ids = PackedInt32Array();
	_base_xf = Array();
	_part_start = PackedInt32Array();
	_part_ids = PackedInt32Array();
	_part_upright = PackedByteArray();
	_order = PackedInt32Array();
	_groups = Array();
	_shared = PackedByteArray();
}
