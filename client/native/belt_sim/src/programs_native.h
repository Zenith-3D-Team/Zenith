#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// Starting other programs on Windows, for client/scripts/menu/programs.gd. Elsewhere there is no such class, and Godot's own
// functions do.

#ifdef _WIN32

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <cstdint>

namespace godot {

// As Godot's OS.create_process and OS.execute, without a window, but for one thing. Godot 4.8 without a console starts every
// program but itself with CREATE_BREAKAWAY_FROM_JOB (os_windows.cpp is_using_con_wrapper). Where Zenith was itself started inside
// a job that programs may not leave, Windows refuses that with "access denied", and neither cmd.exe nor Factorio starts. Here the
// start is then tried once more without the flag: the program stays in the job.
//
// Threads: any. Programs started here are known by their number until they have ended and running() has said so.
class ProgramsNative : public RefCounted {
	GDCLASS(ProgramsNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// The program's number (pid), or -1 (`error` says why).
	int64_t start(const String &p_exe, const PackedStringArray &p_args);
	// Waits for its end: {"code": its exit code or -1 when it didn't start, "output": what it wrote (`p_errors`: to its error output
	// too), "why": why it didn't start}.
	Dictionary run(const String &p_exe, const PackedStringArray &p_args, bool p_errors);
	// Whether start() started this number and running() hasn't yet said that it ended.
	bool knows(int64_t p_pid) const;
	bool running(int64_t p_pid);
	bool kill(int64_t p_pid);
	String error() const;
	// What Windows gets, quoted as Godot quotes it (_quote_command_line_argument): for tests.
	static String command_line(const String &p_exe, const PackedStringArray &p_args);
};

} // namespace godot

#endif
