// MainCoresNative: see main_cores_native.h. GPL-3.0 like the rest of Zenith.

#include "main_cores_native.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

#ifdef _WIN32
// Only these, not <windows.h> (its macros clash with godot-cpp's names), as belt_lines_native.cpp does.
extern "C" __declspec(dllimport) void *__stdcall GetCurrentThread();
extern "C" __declspec(dllimport) int __stdcall GetSystemCpuSetInformation(void *info, uint32_t len,
		uint32_t *returned, void *process, uint32_t flags);
extern "C" __declspec(dllimport) int __stdcall SetThreadSelectedCpuSets(void *thread, const uint32_t *ids,
		uint32_t count);
#endif

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>

using namespace godot;

int MainCoresNative::mode_of(const String &p_value) {
	return p_value.strip_edges().to_lower() == "big" ? MODE_BIG : MODE_OFF; // (default off: big cost the laptop ~1 UPS)
}

Dictionary MainCoresNative::cpu_classes() {
	Dictionary out;
#ifdef _WIN32
	uint32_t n = 0;
	GetSystemCpuSetInformation(nullptr, 0, &n, nullptr, 0);
	if (n == 0) {
		return out;
	}
	std::vector<uint8_t> buf(n);
	if (!GetSystemCpuSetInformation(buf.data(), n, &n, nullptr, 0)) {
		return out;
	}
	// SYSTEM_CPU_SET_INFORMATION: Size (DWORD) 0, Type 4 (0 = CpuSetInformation), Id 8, Group 12,
	// LogicalProcessorIndex 14, EfficiencyClass 18.
	size_t off = 0;
	while (off + 19 <= n) {
		uint32_t size = 0, type = 0, id = 0;
		std::memcpy(&size, &buf[off], 4);
		std::memcpy(&type, &buf[off + 4], 4);
		std::memcpy(&id, &buf[off + 8], 4);
		if (size == 0) {
			break;
		}
		if (type == 0) {
			out[(int64_t)id] = (int64_t)buf[off + 18];
		}
		off += size;
	}
#endif
	return out;
}

PackedInt32Array MainCoresNative::split_ids(const Dictionary &p_classes) {
	PackedInt32Array out;
	const Array keys = p_classes.keys();
	int64_t top = -1;
	int64_t low = -1;
	for (int64_t i = 0; i < keys.size(); i++) {
		const int64_t c = (int64_t)p_classes[keys[i]];
		top = top < 0 ? c : std::max(top, c);
		low = low < 0 ? c : std::min(low, c);
	}
	if (top < 0 || top == low) {
		return out; // nothing, or one class: nothing to prefer
	}
	std::vector<int32_t> ids;
	for (int64_t i = 0; i < keys.size(); i++) {
		if ((int64_t)p_classes[keys[i]] == top) {
			ids.push_back((int32_t)(int64_t)keys[i]);
		}
	}
	std::sort(ids.begin(), ids.end());
	for (int32_t id : ids) {
		out.push_back(id);
	}
	return out;
}

PackedInt32Array MainCoresNative::big_ids() {
	static std::once_flag once;
	static PackedInt32Array ids;
	std::call_once(once, []() { ids = split_ids(cpu_classes()); });
	return ids;
}

bool MainCoresNative::prefer_big_cores_current_thread() {
#ifdef _WIN32
	const PackedInt32Array ids = big_ids();
	if (ids.is_empty()) {
		return false;
	}
	std::vector<uint32_t> v;
	v.reserve(ids.size());
	for (int64_t i = 0; i < ids.size(); i++) {
		v.push_back((uint32_t)ids[i]);
	}
	return SetThreadSelectedCpuSets(GetCurrentThread(), v.data(), (uint32_t)v.size()) != 0;
#else
	return false;
#endif
}

bool MainCoresNative::clear_current_thread() {
#ifdef _WIN32
	return SetThreadSelectedCpuSets(GetCurrentThread(), nullptr, 0) != 0;
#else
	return false;
#endif
}

String MainCoresNative::log_line(int p_mode, const PackedStringArray &p_threads, const PackedInt32Array &p_ids) {
	if (p_mode == MODE_OFF) {
		return "[main-cores] off";
	}
	if (p_ids.is_empty()) {
		return "[main-cores] skipped: one core class";
	}
	String ids;
	for (int64_t i = 0; i < p_ids.size(); i++) {
		ids += (i > 0 ? ", " : "") + String::num_int64(p_ids[i]);
	}
	return "[main-cores] big: " + String(", ").join(p_threads) + " on CPU sets [" + ids + "]";
}

void MainCoresNative::_bind_methods() {
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("mode_of", "value"), &MainCoresNative::mode_of);
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("cpu_classes"), &MainCoresNative::cpu_classes);
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("split_ids", "classes"), &MainCoresNative::split_ids);
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("big_ids"), &MainCoresNative::big_ids);
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("prefer_big_cores_current_thread"),
			&MainCoresNative::prefer_big_cores_current_thread);
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("clear_current_thread"),
			&MainCoresNative::clear_current_thread);
	ClassDB::bind_static_method("MainCoresNative", D_METHOD("log_line", "mode", "threads", "ids"),
			&MainCoresNative::log_line);
	BIND_CONSTANT(MODE_OFF);
	BIND_CONSTANT(MODE_BIG);
}
