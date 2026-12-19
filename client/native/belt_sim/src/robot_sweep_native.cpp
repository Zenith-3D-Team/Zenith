// SPDX-License-Identifier: GPL-3.0-or-later
#include "robot_sweep_native.h"

#include "movers_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>

using namespace godot;

void RobotSweepNative::put(int64_t unit, int slot, bool recorded, double heard, bool bot, const Vector2i &cell) {
	Entry &e = map_[unit];
	e.slot = slot;
	e.recorded = recorded;
	e.heard = heard;
	e.bot = bot;
	e.cell = cell;
}

void RobotSweepNative::erase(int64_t unit) {
	map_.erase(unit);
}

void RobotSweepNative::clear() {
	map_.clear();
	list_.clear();
	at_ = 0;
}

void RobotSweepNative::set_slot(int64_t unit, int slot) {
	if (Entry *e = map_.getptr(unit)) {
		e->slot = slot;
	}
}

void RobotSweepNative::set_recorded(int64_t unit, bool recorded) {
	if (Entry *e = map_.getptr(unit)) {
		e->recorded = recorded;
	}
}

void RobotSweepNative::set_heard(int64_t unit, double heard) {
	if (Entry *e = map_.getptr(unit)) {
		e->heard = heard;
	}
}

void RobotSweepNative::set_bot(int64_t unit, bool bot) {
	if (Entry *e = map_.getptr(unit)) {
		e->bot = bot;
	}
}

void RobotSweepNative::set_cell(int64_t unit, const Vector2i &cell) {
	if (Entry *e = map_.getptr(unit)) {
		e->cell = cell;
	}
}

void RobotSweepNative::forget_target(int64_t unit) {
	if (Entry *e = map_.getptr(unit)) {
		e->has_last = false;
	}
}

Variant RobotSweepNative::target_of(int64_t unit) const {
	const Entry *e = map_.getptr(unit);
	if (e == nullptr || !e->has_last) {
		return Variant();
	}
	return e->last;
}

Array RobotSweepNative::sweep(double latest, double expire, int slice, double grid, bool fogging, Object *store, Object *movers_native,
		const PackedFloat32Array &data, double c_even, double c_odd, double rate) {
	Array out;
	PackedInt64Array expired;
	PackedInt64Array units;
	PackedVector3Array at;
	if (!map_.is_empty()) {
		if (at_ >= (int64_t)list_.size()) {
			list_.clear();
			list_.reserve(map_.size());
			for (const KeyValue<int64_t, Entry> &kv : map_) {
				list_.push_back(kv.key);
			}
			at_ = 0;
		}
		const int64_t end = std::min<int64_t>(at_ + slice, (int64_t)list_.size());
		std::vector<Entry *> picked;
		std::vector<int64_t> picked_units;
		PackedInt32Array slots;
		for (int64_t i = at_; i < end; i++) {
			const int64_t unit = list_[i];
			Entry *e = map_.getptr(unit);
			if (e == nullptr) {
				continue;
			}
			if (latest > 0.0 && latest - e->heard > expire) {
				expired.push_back(unit);
				continue;
			}
			if (e->slot >= 0 && e->recorded) {
				picked.push_back(e);
				picked_units.push_back(unit);
				slots.push_back(e->slot);
			}
		}
		at_ = end;
		MoversNative *st = Object::cast_to<MoversNative>(store);
		MoversNative *mn = Object::cast_to<MoversNative>(movers_native);
		if (!picked.empty() && (st != nullptr || mn != nullptr)) {
			const PackedVector3Array pos = st != nullptr ? st->store_positions(slots, (int)slots.size(), c_even, c_odd, rate)
														 : mn->positions(data, slots, (int)slots.size(), c_even, c_odd, rate);
			for (size_t j = 0; j < picked.size() && (int64_t)j < pos.size(); j++) {
				Entry *e = picked[j];
				const Vector3 p = pos[(int64_t)j];
				e->last = p;
				e->has_last = true;
				const Vector2i cell((int)std::floor((double)p.x / grid), (int)std::floor((double)p.z / grid));
				if (fogging || (e->bot && cell != e->cell)) {
					units.push_back(picked_units[j]);
					at.push_back(p);
				}
			}
		}
	}
	out.push_back(expired);
	out.push_back(units);
	out.push_back(at);
	return out;
}

void RobotSweepNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("put", "unit", "slot", "recorded", "heard", "bot", "cell"), &RobotSweepNative::put);
	ClassDB::bind_method(D_METHOD("erase", "unit"), &RobotSweepNative::erase);
	ClassDB::bind_method(D_METHOD("clear"), &RobotSweepNative::clear);
	ClassDB::bind_method(D_METHOD("set_slot", "unit", "slot"), &RobotSweepNative::set_slot);
	ClassDB::bind_method(D_METHOD("set_recorded", "unit", "recorded"), &RobotSweepNative::set_recorded);
	ClassDB::bind_method(D_METHOD("set_heard", "unit", "heard"), &RobotSweepNative::set_heard);
	ClassDB::bind_method(D_METHOD("set_bot", "unit", "bot"), &RobotSweepNative::set_bot);
	ClassDB::bind_method(D_METHOD("set_cell", "unit", "cell"), &RobotSweepNative::set_cell);
	ClassDB::bind_method(D_METHOD("forget_target", "unit"), &RobotSweepNative::forget_target);
	ClassDB::bind_method(D_METHOD("target_of", "unit"), &RobotSweepNative::target_of);
	ClassDB::bind_method(D_METHOD("size"), &RobotSweepNative::size);
	ClassDB::bind_method(D_METHOD("sweep", "latest", "expire", "slice", "grid", "fogging", "store", "movers_native", "data", "c_even", "c_odd", "rate"),
			&RobotSweepNative::sweep);
}
