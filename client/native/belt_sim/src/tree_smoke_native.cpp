// SPDX-License-Identifier: GPL-3.0-or-later
// TreeSmokeNative: see tree_smoke_native.h.

#include "tree_smoke_native.h"

#include <godot_cpp/core/class_db.hpp>

#include <algorithm>
#include <cmath>
#include <limits>

using namespace godot;

void TreeSmokeNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("setup", "flames", "flames_out", "smoke_in", "smoke_out", "smoulders", "puffs", "most"), &TreeSmokeNative::setup);
	ClassDB::bind_method(D_METHOD("add", "began"), &TreeSmokeNative::add);
	ClassDB::bind_method(D_METHOD("set_fire", "fire", "began", "left"), &TreeSmokeNative::set_fire);
	ClassDB::bind_method(D_METHOD("clear"), &TreeSmokeNative::clear);
	ClassDB::bind_method(D_METHOD("count"), &TreeSmokeNative::count);
	ClassDB::bind_method(D_METHOD("until", "left"), &TreeSmokeNative::until);
	ClassDB::bind_method(D_METHOD("rate", "age", "left"), &TreeSmokeNative::rate);
	ClassDB::bind_method(D_METHOD("step", "now", "delta"), &TreeSmokeNative::step);
	ClassDB::bind_method(D_METHOD("take_over"), &TreeSmokeNative::take_over);
}

// xorshift64: 0 to 1.
double TreeSmokeNative::random() {
	seed_ ^= seed_ << 13;
	seed_ ^= seed_ >> 7;
	seed_ ^= seed_ << 17;
	return (double)(seed_ >> 11) / 9007199254740992.0;
}

void TreeSmokeNative::setup(double flames, double flames_out, double smoke_in, double smoke_out, double smoulders, double puffs, double most) {
	flames_ = flames;
	flames_out_ = std::max(flames_out, 0.01);
	smoke_in_ = std::max(smoke_in, 0.01);
	smoke_out_ = std::max(smoke_out, 0.01);
	smoulders_ = smoulders;
	puffs_ = puffs;
	most_ = most;
}

int TreeSmokeNative::add(double began) {
	int32_t at;
	if (free_.empty()) {
		at = (int32_t)fires_.size();
		fires_.emplace_back();
	} else {
		at = free_.back();
		free_.pop_back();
	}
	Fire &f = fires_[(size_t)at];
	f.began = began;
	f.left = -1.0;
	f.used = true;
	return at;
}

void TreeSmokeNative::set_fire(int fire, double began, double left) {
	if (fire < 0 || fire >= (int)fires_.size() || !fires_[(size_t)fire].used) {
		return;
	}
	fires_[(size_t)fire].began = began;
	fires_[(size_t)fire].left = left;
}

void TreeSmokeNative::clear() {
	fires_.clear();
	free_.clear();
	over_.clear();
}

int TreeSmokeNative::count() const {
	return (int)(fires_.size() - free_.size() - over_.size());
}

double TreeSmokeNative::until(double left) const {
	if (left < 0.0) {
		return std::numeric_limits<double>::infinity();
	}
	if (left <= flames_ + flames_out_ + 1.0) {
		return std::min(flames_, left) + smoulders_;
	}
	return left;
}

double TreeSmokeNative::rate(double age, double left) const {
	const double from = left < 0.0 ? flames_ : std::min(flames_, left);
	const double in = std::clamp((age - from) / smoke_in_, 0.0, 1.0);
	const double out = left < 0.0 ? 1.0 : std::clamp(1.0 - (age - until(left)) / smoke_out_, 0.0, 1.0);
	return puffs_ * in * out;
}

PackedInt32Array TreeSmokeNative::step(double now, double delta) {
	PackedInt32Array out;
	double all = 0.0;
	for (size_t i = 0; i < fires_.size(); i++) {
		Fire &f = fires_[i];
		if (!f.used) {
			continue;
		}
		if (f.left >= 0.0 && now - f.began > until(f.left) + smoke_out_) {
			f.used = false;
			over_.push_back((int32_t)i);
			continue;
		}
		all += rate(now - f.began, f.left);
	}
	const double share = all > most_ ? most_ / all : 1.0;
	if (all <= 0.0) {
		return out;
	}
	for (size_t i = 0; i < fires_.size(); i++) {
		const Fire &f = fires_[i];
		if (f.used && random() < delta * share * rate(now - f.began, f.left)) {
			out.push_back((int32_t)i);
		}
	}
	return out;
}

PackedInt32Array TreeSmokeNative::take_over() {
	PackedInt32Array out;
	for (int32_t i : over_) {
		out.push_back(i);
		free_.push_back(i);
	}
	over_.clear();
	return out;
}
