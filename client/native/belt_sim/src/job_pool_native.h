// JobPoolNative: Zenith's own job threads (walk-stutter plan, design point 1), beside Godot's WorkerThreadPool.
//
// Why: with the render thread on its own (Godot 4.7.2 thread model 2) the render thread is itself a task of
// WorkerThreadPool, and while it waits for commands it waits collaboratively: it takes the next ordinary task of
// that pool. A 50-300 ms model read picked up that way holds every draw until it returns. Jobs submitted here run on
// std::threads of this pool only, which Godot's pump never runs; Godot's own tasks (culling, pipelines, the loader,
// the belt job) stay on its pool.
//
// - Threads: clamp(logical cores - 4, 1, 6) (auto_threads), or a count given to start().
// - Two lanes: 0 near (what the view waits for: model reads) and 1 far (cache trims, remnants); a free thread
//   always takes the oldest near job first, then the oldest far one. Within a lane jobs start in submit order.
// - Every job has a serial (1, 2, ...). cancel() drops a queued job at once; a running one finishes and is
//   dropped when the main thread next drains.
// - The done-queue: finished jobs wait there for the main thread. drain(budget) calls each one's on_done (if it
//   has one) with its result and frees it, under a time budget; jobs without one are listed and kept until take()
//   or release(). So a job's Callable, its `hold` and its result are always freed on the thread that drains or
//   takes it (the main thread), never on a pool thread and never inside a wait: nothing renderer-owned is let go
//   on a job thread by the pool itself (the 0.3.1 hang: a worker's mesh freed inside the pool's wait).
// - stop() (and the destructor): queued jobs dropped, running ones finished, every thread joined.
//
// What a job may touch: its inputs are immutable snapshots (packed arrays, a RefCounted object that main does not
// change until the job is done, like model_library.gd's Load), never live Dictionaries, Resources or nodes shared
// with the main thread. A GDScript Callable runs on the pool thread like a WorkerThreadPool task: pure CPU work,
// FileAccess, Image, GLTFDocument / GLTFState on its own state, creating (not freeing shared) resources. No scene
// tree, no RenderingServer reads, no waiting on the main thread. Objects a job makes and drops itself are freed
// on its thread, as on WorkerThreadPool.
//
// Why a GDScript Callable is safe on a bare std::thread in Godot 4.7.2: the thread gets its own Thread caller id at
// first use (thread_local, never the main thread's), GDScriptLanguage has no thread_enter/thread_exit of its own
// (ScriptServer::thread_enter, which Godot's Thread calls, does nothing for it), and its per-thread state (call stack,
// debug error) is thread_local, made on first call. So it runs as on one of WorkerThreadPool's threads.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/variant.hpp>

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <vector>

namespace godot {

class JobPoolNative : public RefCounted {
	GDCLASS(JobPoolNative, RefCounted)

public:
	enum State {
		STATE_NONE = 0, // unknown serial, or already taken / released / cancelled
		STATE_QUEUED = 1,
		STATE_RUNNING = 2,
		STATE_DONE = 3,
	};

	JobPoolNative();
	~JobPoolNative();

	// clamp(logical - 4, 1, 6).
	static int auto_threads(int logical);

	// The calling thread's CPU time in microseconds (user + kernel; -1 where the system has no thread clock):
	// thread_clock.cpp. The stutter probe and the spike log set it beside the wall clock (cam-spike F0).
	static int64_t thread_cpu_usec();

	// Starts `threads` job threads (0 or less: auto_threads of this machine). Once started, a second call does
	// nothing. Returns the number running.
	int start(int threads);
	int thread_count() const;
	// Queued jobs dropped (freed here), running ones finished, threads joined. start() may be called again.
	void stop();

	// A GDScript (or any) Callable, run with no arguments on a job thread. `hold` is kept with the job until
	// it is drained, taken or released (on the main thread): e.g. the object whose method `fn` is, since a
	// Callable does not keep a RefCounted alive. `on_done`, when valid, is called on the main thread by drain()
	// with the job's result.
	int64_t submit(const Callable &fn, int lane, const Variant &hold, const Callable &on_done);
	// The same for C++ callers (later native jobs).
	int64_t submit_native(std::function<Variant()> fn, int lane);
	// Tests: a job that sleeps `usec` and returns `value`, its serial written to the run log when it starts.
	int64_t submit_test(int usec, const Variant &value, int lane);

	int state(int64_t serial) const;
	bool is_done(int64_t serial) const;
	// Blocks until the job is done; one still queued is taken off its lane and run on the calling thread.
	void wait(int64_t serial);
	// The job's result (waiting for it first); the job is freed here.
	Variant take(int64_t serial);
	// Forgets a job: queued, it is dropped now; running, it is dropped once done (next drain); done, freed now.
	void release(int64_t serial);
	// release(), saying whether the job will never have run (it was still queued).
	bool cancel(int64_t serial);

	// Main thread: finished jobs in finish order. Each with an on_done gets it called (with its result) and is
	// freed; the others are returned and kept for take()/release(). Cancelled ones are freed. Stops once
	// `budget_usec` is spent (at least one job is handled); 0 or less: no limit.
	PackedInt64Array drain(int budget_usec);

	// Queued + running jobs, and the done ones not yet drained or taken.
	int pending() const;
	int queued(int lane) const;
	int64_t jobs_run() const;
	// Tests: the serials of submit_test jobs in the order they started (cleared by the call).
	PackedInt64Array take_run_log();

protected:
	static void _bind_methods();

private:
	struct Job {
		int64_t serial = 0;
		int lane = 0;
		int state = STATE_QUEUED;
		bool cancelled = false;
		Callable fn;
		std::function<Variant()> native;
		Variant hold;
		Callable on_done;
		Variant result;
	};

	int64_t _push(std::unique_ptr<Job> job);
	void _worker();
	void _run(Job *job);
	Job *_find(int64_t serial) const;
	std::unique_ptr<Job> _erase(int64_t serial);
	void _wait_locked(std::unique_lock<std::mutex> &lock, int64_t serial);

	mutable std::mutex _m;
	std::condition_variable _work;
	std::condition_variable _finished;
	std::deque<int64_t> _lanes[2];
	std::deque<int64_t> _done;
	std::unordered_map<int64_t, std::unique_ptr<Job>> _jobs;
	std::vector<std::thread> _threads;
	bool _stopping = false;
	int64_t _next = 1;
	int64_t _ran = 0;
	std::mutex _log_m;
	std::vector<int64_t> _run_log;
};

} // namespace godot
