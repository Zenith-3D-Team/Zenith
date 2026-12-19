#pragma once
// (v2-worker-cost, testing) A sampling profiler for one native thread: every `period_us` the thread is suspended, its
// stack unwound a few frames and the program counters written as offsets into this library (0 = outside it), one
// sample a line ("<n> <off0> <off1> ..."), to a file the sampler appends to about every second.
// tools/belt_live/v2/sampler_report.py resolves the offsets with the library's .map file. Windows x64 only; elsewhere
// start() does nothing.

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>

namespace belt_sampler {

class Sampler {
public:
	~Sampler() { stop(); }
	// `thread`: a native thread handle (std::thread::native_handle()) with suspend and get-context rights.
	void start(void *thread, const std::string &path, int period_us = 1000, int depth = 12);
	void stop();
	bool running() const { return th_.joinable(); }

private:
	std::thread th_;
	std::atomic<bool> stop_{ false };
};

} // namespace belt_sampler
