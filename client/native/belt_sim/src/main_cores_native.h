#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// MainCoresNative (--main-cores=big|off): the client's busiest threads (main, render, belt draw job) asked
// onto the big cores of a hybrid CPU. On a Ryzen AI 9 HX 370 laptop Windows often ran the client's main
// thread (about 14.6 of 16.7 ms busy) on a small Zen5c core: 4.0-4.7% of frames over 20.8 ms; steered
// from outside onto the big cores 1.9%. Windows: GetSystemCpuSetInformation's EfficiencyClass per CPU
// set, SetThreadSelectedCpuSets on the calling thread (a preference the scheduler keeps, not an affinity
// mask). Elsewhere (and on a CPU with one class) every call does nothing. The switch, the split and the
// log line are here; GDScript only calls in where a thread starts (main_cores.gd).

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>

namespace godot {

class MainCoresNative : public RefCounted {
	GDCLASS(MainCoresNative, RefCounted)

public:
	enum Mode {
		MODE_OFF = 0,
		MODE_BIG = 1,
	};

	// The switch's value ("big", "off"; "" = not given = big). Anything else counts as big.
	static int mode_of(const String &p_value);
	// CPU set id -> efficiency class (higher = faster). Empty off Windows or when the query fails.
	static Dictionary cpu_classes();
	// The ids of the highest class when there are two classes or more, sorted; empty with one class.
	static PackedInt32Array split_ids(const Dictionary &p_classes);
	// split_ids(cpu_classes()), read once a run.
	static PackedInt32Array big_ids();
	// The calling thread onto big_ids(). False (nothing done) off Windows, with one class, or refused.
	static bool prefer_big_cores_current_thread();
	// The calling thread's CPU set preference cleared (anywhere again). False off Windows.
	static bool clear_current_thread();
	// The one log line: "[main-cores] off", "[main-cores] skipped: one core class",
	// "[main-cores] big: main, render, belt job on CPU sets [...]".
	static String log_line(int p_mode, const PackedStringArray &p_threads, const PackedInt32Array &p_ids);

protected:
	static void _bind_methods();
};

} // namespace godot
