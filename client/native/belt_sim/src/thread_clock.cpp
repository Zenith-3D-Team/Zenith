// The calling thread's CPU time (user + kernel), for the stutter probe and the spike log (cam-spike F0):
// a frame long on the wall clock with little CPU time was the main thread stood still (blocked or not
// scheduled), not working. Kept apart from the Godot headers (windows.h).
#include <cstdint>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <time.h>
#endif

int64_t f3d_thread_cpu_usec() {
#ifdef _WIN32
	FILETIME created, exited, kernel, user;
	if (!GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user)) {
		return -1;
	}
	const uint64_t k = ((uint64_t)kernel.dwHighDateTime << 32) | kernel.dwLowDateTime;
	const uint64_t u = ((uint64_t)user.dwHighDateTime << 32) | user.dwLowDateTime;
	return (int64_t)((k + u) / 10); // 100 ns units
#elif defined(CLOCK_THREAD_CPUTIME_ID)
	timespec ts;
	if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) {
		return -1;
	}
	return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
#else
	return -1;
#endif
}
