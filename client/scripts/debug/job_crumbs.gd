extends RefCounted
## What each of Zenith's jobs is doing, for a program that doesn't end: which job each thread has, since when and at which
## step (begin(), at(), done()), and what still waits for a thread, by label. Kept by world/job_pool.gd and world/workers.gd,
## said in the log by stall_watchdog.gd once closing takes CLOSING_SAY_MSEC, and by menu/exit_guard.gd when it ends the
## program. Any thread; depends on nothing but Switches, so every script can use it.

const Switches := preload("res://scripts/switches.gd")
const CLOSING_SAY_MSEC := 3000
const CLOSING_REPEAT_MSEC := 5000

## --slow-disk=<ms> (Diagnostic, default 0): each file looked at in a cache's tidying, each file and each MB of a model read
## takes that much longer, as on a hard disk that has nothing in memory yet.
static var slow_disk := maxi(0, int(Switches.value("--slow-disk", "0")))
## When closing began (Time.get_ticks_msec; 0: the program is open) and what the main thread is at (workers.gd step()).
static var closing_since := 0
static var _mutex := Mutex.new()
static var _now := {}  # thread id -> [label, since (msec), step, since]
static var _waiting := {}  # tag -> label, for jobs no thread has yet
static var _tag := 0


## A job put in a queue: its tag for begin() or dropped().
static func queued(label: String) -> int:
	_mutex.lock()
	_tag += 1
	var tag := _tag
	_waiting[tag] = label if label != "" else "?"
	_mutex.unlock()
	return tag


static func dropped(tag: int) -> void:
	_mutex.lock()
	_waiting.erase(tag)
	_mutex.unlock()


## The queue is gone, with every job in it.
static func forget_queue() -> void:
	_mutex.lock()
	_waiting.clear()
	_mutex.unlock()


## This thread has the job now. Gives what it had before (a job run while waiting inside another), for done().
static func begin(tag: int, label: String) -> Array:
	var t := Time.get_ticks_msec()
	var id := OS.get_thread_caller_id()
	_mutex.lock()
	_waiting.erase(tag)
	var before: Array = _now.get(id, [])
	_now[id] = [label if label != "" else "?", t, "", t]
	_mutex.unlock()
	return before


static func done(before := []) -> void:
	var id := OS.get_thread_caller_id()
	_mutex.lock()
	if before.is_empty():
		_now.erase(id)
	else:
		_now[id] = before
	_mutex.unlock()


## The step this thread's job is at; nothing outside a job.
static func at(step: String) -> void:
	var id := OS.get_thread_caller_id()
	_mutex.lock()
	var job: Array = _now.get(id, [])
	if not job.is_empty():
		job[2] = step
		job[3] = Time.get_ticks_msec()
	_mutex.unlock()


## `fn` run with its crumbs; what JobPool's threads call.
static func run(fn: Callable, tag: int, label: String) -> Variant:
	var before := begin(tag, label)
	var out: Variant = fn.call()
	done(before)
	return out


## --slow-disk's wait for `pieces` files or MB.
static func disk(pieces := 1) -> void:
	if slow_disk > 0:
		OS.delay_msec(slow_disk * pieces)


## A line for each job on a thread, then one for the queue.
static func lines() -> PackedStringArray:
	var out := PackedStringArray()
	var t := Time.get_ticks_msec()
	var counts := {}
	_mutex.lock()
	for id: int in _now:
		var job: Array = _now[id]
		out.append("%s: \"%s\" for %.1f s%s" % ["the main thread" if id == OS.get_main_thread_id() else "thread %d" % id, job[0],
			(t - int(job[1])) / 1000.0, ", at: %s for %.1f s" % [job[2], (t - int(job[3])) / 1000.0] if job[2] != "" else ""])
	for label: String in _waiting.values():
		counts[label] = int(counts.get(label, 0)) + 1
	_mutex.unlock()
	if out.is_empty():
		out.append("no job on any thread")
	var parts := PackedStringArray()
	for label: String in counts:
		parts.append("%s %d" % [label, counts[label]])
	out.append("waiting for a thread: " + (", ".join(parts) if not parts.is_empty() else "none"))
	return out
