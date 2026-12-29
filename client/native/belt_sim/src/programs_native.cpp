// SPDX-License-Identifier: GPL-3.0-or-later

#include "programs_native.h"

#ifdef _WIN32

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/char_string.hpp>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <mutex>
#include <unordered_map>
#include <vector>

using namespace godot;

namespace {

std::mutex programs_mutex;
std::unordered_map<int64_t, HANDLE> programs; // held, so Windows gives the number to no other program
DWORD last_why = ERROR_SUCCESS;

String message_of(DWORD p_code) {
	wchar_t text[512] = { 0 };
	DWORD n = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, p_code, 0, text, 511, nullptr);
	while (n > 0 && (text[n - 1] == L'\r' || text[n - 1] == L'\n' || text[n - 1] == L' ')) {
		text[--n] = 0;
	}
	return n > 0 ? String(text) : String("error ") + String::num_int64((int64_t)p_code);
}

// As Godot's: quotes round what has one of these in it, and nothing else.
String quoted(const String &p_text) {
	static const char32_t special[] = U" &()[]{}^=;!'+,`~";
	for (int64_t i = 0; i < p_text.length(); i++) {
		for (const char32_t *c = special; *c != 0; c++) {
			if (p_text[i] == *c) {
				return "\"" + p_text + "\"";
			}
		}
	}
	return p_text;
}

// ERROR_SUCCESS, or why it didn't start.
DWORD create(const String &p_line, bool p_inherit, DWORD p_flags, STARTUPINFOW *p_startup, PROCESS_INFORMATION *r_info) {
	const Char16String line = p_line.utf16();
	const DWORD flags = NORMAL_PRIORITY_CLASS | CREATE_NO_WINDOW | p_flags;
	DWORD why = ERROR_SUCCESS;
	for (const DWORD leave : { (DWORD)CREATE_BREAKAWAY_FROM_JOB, (DWORD)0 }) {
		// (CreateProcessW may write into the line: a copy for each try.)
		std::vector<wchar_t> text((const wchar_t *)line.get_data(), (const wchar_t *)line.get_data() + line.length() + 1);
		if (CreateProcessW(nullptr, text.data(), nullptr, nullptr, p_inherit, flags | leave, nullptr, nullptr, p_startup, r_info)) {
			return ERROR_SUCCESS;
		}
		why = GetLastError();
		if (why != ERROR_ACCESS_DENIED) {
			break;
		}
	}
	return why;
}

String text_of(const std::vector<char> &p_bytes) {
	if (p_bytes.empty()) {
		return String();
	}
	const int n = MultiByteToWideChar(CP_ACP, 0, p_bytes.data(), (int)p_bytes.size(), nullptr, 0);
	std::vector<wchar_t> wide((size_t)n);
	if (n <= 0 || MultiByteToWideChar(CP_ACP, 0, p_bytes.data(), (int)p_bytes.size(), wide.data(), n) == 0) {
		return String::utf8(p_bytes.data(), (int64_t)p_bytes.size());
	}
	return String::utf16((const char16_t *)wide.data(), n);
}

} // namespace

String ProgramsNative::command_line(const String &p_exe, const PackedStringArray &p_args) {
	String exe = p_exe;
	if (exe.is_absolute_path()) {
		exe = exe.simplify_path().replace("/", "\\");
		if (exe.length() + 1 >= MAX_PATH && !exe.begins_with("\\\\")) {
			exe = "\\\\?\\" + exe;
		}
	}
	String line = quoted(exe);
	for (int64_t i = 0; i < p_args.size(); i++) {
		line += " " + quoted(p_args[i]);
	}
	return line;
}

int64_t ProgramsNative::start(const String &p_exe, const PackedStringArray &p_args) {
	STARTUPINFOW si = {};
	si.cb = sizeof(si);
	PROCESS_INFORMATION pi = {};
	const DWORD why = create(command_line(p_exe, p_args), false, 0, &si, &pi);
	std::lock_guard<std::mutex> lock(programs_mutex);
	last_why = why;
	if (why != ERROR_SUCCESS) {
		return -1;
	}
	CloseHandle(pi.hThread);
	const int64_t pid = (int64_t)pi.dwProcessId;
	const auto old = programs.find(pid); // one that has ended, and that nobody asked about since
	if (old != programs.end()) {
		CloseHandle(old->second);
	}
	programs[pid] = pi.hProcess;
	return pid;
}

Dictionary ProgramsNative::run(const String &p_exe, const PackedStringArray &p_args, bool p_errors) {
	Dictionary out;
	out["code"] = -1;
	out["output"] = String();
	out["why"] = String();
	SECURITY_ATTRIBUTES inherited = { sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE };
	HANDLE from = nullptr;
	HANDLE to = nullptr;
	if (!CreatePipe(&from, &to, &inherited, 0)) {
		out["why"] = message_of(GetLastError());
		return out;
	}
	// Only this one handle is passed on, not what else Zenith has open.
	SIZE_T size = 0;
	InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
	std::vector<uint8_t> list(size);
	STARTUPINFOEXW si = {};
	si.StartupInfo.cb = sizeof(si);
	si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
	si.StartupInfo.hStdOutput = to;
	si.StartupInfo.hStdError = p_errors ? to : nullptr;
	si.lpAttributeList = (LPPROC_THREAD_ATTRIBUTE_LIST)list.data();
	PROCESS_INFORMATION pi = {};
	DWORD why = ERROR_SUCCESS;
	if (!InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &size)) {
		why = GetLastError();
	} else {
		if (!UpdateProcThreadAttribute(si.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, &to, sizeof(HANDLE), nullptr, nullptr)) {
			why = GetLastError();
		} else {
			why = create(command_line(p_exe, p_args), true, EXTENDED_STARTUPINFO_PRESENT, &si.StartupInfo, &pi);
		}
		DeleteProcThreadAttributeList(si.lpAttributeList);
	}
	CloseHandle(to); // only the program writes; the reading below ends with it
	if (why != ERROR_SUCCESS) {
		CloseHandle(from);
		out["why"] = message_of(why);
		return out;
	}
	std::vector<char> bytes;
	char chunk[4096];
	DWORD read = 0;
	while (ReadFile(from, chunk, sizeof(chunk), &read, nullptr) && read > 0) {
		bytes.insert(bytes.end(), chunk, chunk + read);
	}
	CloseHandle(from);
	WaitForSingleObject(pi.hProcess, INFINITE);
	DWORD code = 0;
	GetExitCodeProcess(pi.hProcess, &code);
	CloseHandle(pi.hThread);
	CloseHandle(pi.hProcess);
	out["code"] = (int64_t)(int32_t)code;
	out["output"] = text_of(bytes);
	return out;
}

bool ProgramsNative::knows(int64_t p_pid) const {
	std::lock_guard<std::mutex> lock(programs_mutex);
	return programs.count(p_pid) > 0;
}

bool ProgramsNative::running(int64_t p_pid) {
	std::lock_guard<std::mutex> lock(programs_mutex);
	const auto it = programs.find(p_pid);
	if (it == programs.end()) {
		return false;
	}
	if (WaitForSingleObject(it->second, 0) == WAIT_TIMEOUT) {
		return true;
	}
	CloseHandle(it->second);
	programs.erase(it);
	return false;
}

bool ProgramsNative::kill(int64_t p_pid) {
	std::lock_guard<std::mutex> lock(programs_mutex);
	const auto it = programs.find(p_pid);
	if (it == programs.end()) {
		return false;
	}
	const bool ended = TerminateProcess(it->second, 0) != 0;
	CloseHandle(it->second);
	programs.erase(it);
	return ended;
}

String ProgramsNative::error() const {
	std::lock_guard<std::mutex> lock(programs_mutex);
	return last_why == ERROR_SUCCESS ? String() : message_of(last_why);
}

void ProgramsNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("start", "exe", "args"), &ProgramsNative::start);
	ClassDB::bind_method(D_METHOD("run", "exe", "args", "errors"), &ProgramsNative::run);
	ClassDB::bind_method(D_METHOD("knows", "pid"), &ProgramsNative::knows);
	ClassDB::bind_method(D_METHOD("running", "pid"), &ProgramsNative::running);
	ClassDB::bind_method(D_METHOD("kill", "pid"), &ProgramsNative::kill);
	ClassDB::bind_method(D_METHOD("error"), &ProgramsNative::error);
	ClassDB::bind_static_method("ProgramsNative", D_METHOD("command_line", "exe", "args"), &ProgramsNative::command_line);
}

#endif
