// JobPoolNative: see job_pool_native.h.
#include "job_pool_native.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>

#include <algorithm>
#include <chrono>

using namespace godot;

int64_t f3d_thread_cpu_usec(); // thread_clock.cpp

namespace {

int64_t now_usec() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

bool drop_from(std::deque<int64_t> &q, int64_t serial) {
	auto it = std::find(q.begin(), q.end(), serial);
	if (it == q.end()) {
		return false;
	}
	q.erase(it);
	return true;
}

} // namespace

JobPoolNative::JobPoolNative() {}

JobPoolNative::~JobPoolNative() {
	stop();
	std::unordered_map<int64_t, std::unique_ptr<Job>> left;
	{
		std::lock_guard<std::mutex> lock(_m);
		left.swap(_jobs);
		_done.clear();
	}
	// (freed here, outside the lock: on the thread that lets the pool go)
}

int JobPoolNative::auto_threads(int logical) {
	return std::clamp(logical - 4, 1, 6);
}

int JobPoolNative::start(int threads) {
	std::lock_guard<std::mutex> lock(_m);
	if (!_threads.empty()) {
		return (int)_threads.size();
	}
	if (threads <= 0) {
		threads = auto_threads((int)std::thread::hardware_concurrency());
	}
	threads = std::clamp(threads, 1, 64);
	_stopping = false;
	for (int i = 0; i < threads; i++) {
		_threads.emplace_back(&JobPoolNative::_worker, this);
	}
	return (int)_threads.size();
}

int JobPoolNative::thread_count() const {
	std::lock_guard<std::mutex> lock(_m);
	return (int)_threads.size();
}

void JobPoolNative::stop() {
	std::vector<std::unique_ptr<Job>> dropped;
	std::vector<std::thread> threads;
	{
		std::lock_guard<std::mutex> lock(_m);
		_stopping = true;
		for (auto &lane : _lanes) {
			for (int64_t s : lane) {
				auto it = _jobs.find(s);
				if (it != _jobs.end()) {
					dropped.push_back(std::move(it->second));
					_jobs.erase(it);
				}
			}
			lane.clear();
		}
		threads.swap(_threads);
	}
	_work.notify_all();
	for (std::thread &t : threads) {
		if (t.joinable()) {
			t.join(); // a running job finishes first (it lands in the done-queue)
		}
	}
	{
		std::lock_guard<std::mutex> lock(_m);
		_stopping = false;
	}
	_finished.notify_all();
	// `dropped` freed here, on the caller's thread.
}

int64_t JobPoolNative::_push(std::unique_ptr<Job> job) {
	int64_t serial;
	{
		std::lock_guard<std::mutex> lock(_m);
		serial = _next++;
		job->serial = serial;
		job->lane = job->lane == 1 ? 1 : 0;
		_lanes[job->lane].push_back(serial);
		_jobs[serial] = std::move(job);
	}
	_work.notify_one();
	return serial;
}

int64_t JobPoolNative::submit(const Callable &fn, int lane, const Variant &hold, const Callable &on_done) {
	auto job = std::make_unique<Job>();
	job->fn = fn;
	job->lane = lane;
	job->hold = hold;
	job->on_done = on_done;
	return _push(std::move(job));
}

int64_t JobPoolNative::submit_native(std::function<Variant()> fn, int lane) {
	auto job = std::make_unique<Job>();
	job->native = std::move(fn);
	job->lane = lane;
	return _push(std::move(job));
}

int64_t JobPoolNative::submit_test(int usec, const Variant &value, int lane) {
	auto job = std::make_unique<Job>();
	job->lane = lane;
	// The serial is only known once pushed: the job reads it back through a shared cell.
	auto cell = std::make_shared<int64_t>(0);
	job->native = [this, usec, value, cell]() -> Variant {
		{
			std::lock_guard<std::mutex> lock(_log_m);
			_run_log.push_back(*cell);
		}
		if (usec > 0) {
			std::this_thread::sleep_for(std::chrono::microseconds(usec));
		}
		return value;
	};
	std::lock_guard<std::mutex> hold_log(_log_m); // (the job can't log before its serial is in the cell)
	int64_t serial = _push(std::move(job));
	*cell = serial;
	return serial;
}

JobPoolNative::Job *JobPoolNative::_find(int64_t serial) const {
	auto it = _jobs.find(serial);
	return it == _jobs.end() ? nullptr : it->second.get();
}

std::unique_ptr<JobPoolNative::Job> JobPoolNative::_erase(int64_t serial) {
	auto it = _jobs.find(serial);
	if (it == _jobs.end()) {
		return nullptr;
	}
	std::unique_ptr<Job> out = std::move(it->second);
	_jobs.erase(it);
	return out;
}

void JobPoolNative::_run(Job *job) {
	// Called without the lock; `job` stays in _jobs while it runs (release only marks a running job).
	Variant r;
	if (job->native) {
		r = job->native();
	} else if (job->fn.is_valid()) {
		r = job->fn.callv(Array());
	}
	std::lock_guard<std::mutex> lock(_m);
	// Moved under the lock, so `r` is nil when it ends: the moment the lock goes, main may release, take or
	// drain the job, and the result must then be let go there, never here on the job thread.
	job->result = std::move(r);
	job->state = STATE_DONE;
	_done.push_back(job->serial);
	_ran++;
}

void JobPoolNative::_worker() {
	std::unique_lock<std::mutex> lock(_m);
	for (;;) {
		_work.wait(lock, [this]() { return _stopping || !_lanes[0].empty() || !_lanes[1].empty(); });
		if (_stopping) {
			return;
		}
		std::deque<int64_t> &lane = _lanes[0].empty() ? _lanes[1] : _lanes[0];
		int64_t serial = lane.front();
		lane.pop_front();
		Job *job = _find(serial);
		if (job == nullptr) {
			continue;
		}
		job->state = STATE_RUNNING;
		lock.unlock();
		_run(job);
		lock.lock();
		_finished.notify_all();
	}
}

int JobPoolNative::state(int64_t serial) const {
	std::lock_guard<std::mutex> lock(_m);
	Job *job = _find(serial);
	return job == nullptr ? STATE_NONE : job->state;
}

bool JobPoolNative::is_done(int64_t serial) const {
	return state(serial) == STATE_DONE;
}

void JobPoolNative::_wait_locked(std::unique_lock<std::mutex> &lock, int64_t serial) {
	Job *job = _find(serial);
	if (job == nullptr) {
		return;
	}
	if (job->state == STATE_QUEUED) {
		drop_from(_lanes[job->lane], serial);
		job->state = STATE_RUNNING;
		lock.unlock();
		_run(job); // here, on the caller's thread
		lock.lock();
		_finished.notify_all();
		return;
	}
	_finished.wait(lock, [this, serial]() {
		Job *j = _find(serial);
		return j == nullptr || j->state != STATE_RUNNING;
	});
}

void JobPoolNative::wait(int64_t serial) {
	std::unique_lock<std::mutex> lock(_m);
	_wait_locked(lock, serial);
}

Variant JobPoolNative::take(int64_t serial) {
	std::unique_ptr<Job> job;
	{
		std::unique_lock<std::mutex> lock(_m);
		_wait_locked(lock, serial);
		job = _erase(serial);
		if (job == nullptr) {
			return Variant();
		}
		drop_from(_done, serial);
	}
	Variant out = job->result;
	job.reset(); // freed here
	return out;
}

bool JobPoolNative::cancel(int64_t serial) {
	std::unique_ptr<Job> job;
	bool never_ran = false;
	{
		std::lock_guard<std::mutex> lock(_m);
		Job *j = _find(serial);
		if (j == nullptr) {
			return false;
		}
		if (j->state == STATE_RUNNING) {
			j->cancelled = true; // dropped by drain() once done
			return false;
		}
		never_ran = j->state == STATE_QUEUED;
		if (never_ran) {
			drop_from(_lanes[j->lane], serial);
		} else {
			drop_from(_done, serial);
		}
		job = _erase(serial);
	}
	job.reset(); // freed here
	return never_ran;
}

void JobPoolNative::release(int64_t serial) {
	cancel(serial);
}

PackedInt64Array JobPoolNative::drain(int budget_usec) {
	PackedInt64Array out;
	int64_t start = now_usec();
	int handled = 0;
	for (;;) {
		if (handled > 0 && budget_usec > 0 && now_usec() - start >= budget_usec) {
			break;
		}
		std::unique_ptr<Job> job;
		int64_t serial = 0;
		{
			std::lock_guard<std::mutex> lock(_m);
			if (_done.empty()) {
				break;
			}
			serial = _done.front();
			_done.pop_front();
			Job *j = _find(serial);
			if (j == nullptr) {
				continue;
			}
			if (j->cancelled || j->on_done.is_valid()) {
				job = _erase(serial);
			}
		}
		handled++;
		if (job == nullptr) {
			out.push_back(serial); // kept for take() / release()
			continue;
		}
		if (!job->cancelled) {
			job->on_done.call(job->result);
		}
		job.reset(); // freed here
	}
	return out;
}

int JobPoolNative::pending() const {
	std::lock_guard<std::mutex> lock(_m);
	return (int)_jobs.size();
}

int JobPoolNative::queued(int lane) const {
	std::lock_guard<std::mutex> lock(_m);
	return (int)_lanes[lane == 1 ? 1 : 0].size();
}

int64_t JobPoolNative::jobs_run() const {
	std::lock_guard<std::mutex> lock(_m);
	return _ran;
}

PackedInt64Array JobPoolNative::take_run_log() {
	std::lock_guard<std::mutex> lock(_log_m);
	PackedInt64Array out;
	for (int64_t s : _run_log) {
		out.push_back(s);
	}
	_run_log.clear();
	return out;
}

int64_t JobPoolNative::thread_cpu_usec() {
	return f3d_thread_cpu_usec();
}

void JobPoolNative::_bind_methods() {
	ClassDB::bind_static_method("JobPoolNative", D_METHOD("thread_cpu_usec"), &JobPoolNative::thread_cpu_usec);
	ClassDB::bind_static_method("JobPoolNative", D_METHOD("auto_threads", "logical"), &JobPoolNative::auto_threads);
	ClassDB::bind_method(D_METHOD("start", "threads"), &JobPoolNative::start, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("thread_count"), &JobPoolNative::thread_count);
	ClassDB::bind_method(D_METHOD("stop"), &JobPoolNative::stop);
	ClassDB::bind_method(D_METHOD("submit", "fn", "lane", "hold", "on_done"), &JobPoolNative::submit, DEFVAL(0), DEFVAL(Variant()), DEFVAL(Callable()));
	ClassDB::bind_method(D_METHOD("submit_test", "usec", "value", "lane"), &JobPoolNative::submit_test, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("state", "serial"), &JobPoolNative::state);
	ClassDB::bind_method(D_METHOD("is_done", "serial"), &JobPoolNative::is_done);
	ClassDB::bind_method(D_METHOD("wait", "serial"), &JobPoolNative::wait);
	ClassDB::bind_method(D_METHOD("take", "serial"), &JobPoolNative::take);
	ClassDB::bind_method(D_METHOD("release", "serial"), &JobPoolNative::release);
	ClassDB::bind_method(D_METHOD("cancel", "serial"), &JobPoolNative::cancel);
	ClassDB::bind_method(D_METHOD("drain", "budget_usec"), &JobPoolNative::drain, DEFVAL(0));
	ClassDB::bind_method(D_METHOD("pending"), &JobPoolNative::pending);
	ClassDB::bind_method(D_METHOD("queued", "lane"), &JobPoolNative::queued);
	ClassDB::bind_method(D_METHOD("jobs_run"), &JobPoolNative::jobs_run);
	ClassDB::bind_method(D_METHOD("take_run_log"), &JobPoolNative::take_run_log);
}
