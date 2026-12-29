extends RefCounted
## Work on Godot's own worker threads (WorkerThreadPool), and their end. Everything the client gives them goes through here
## (tools/rule_enforcer.py gd_worker_task looks); Zenith's own job threads are job_pool.gd.
##
## Why: Godot 4.8 lets few tasks of low priority run at once (one, on a computer with four threads) and keeps the rest in a
## second queue. When the program ends while one still waits there, each idle worker looks once, sees work left and goes
## back to sleep; the one that runs the waiting tasks wakes nobody, and Godot waits for ever for the others to say they are
## idle (core/object/worker_thread_pool.cpp, exit_languages_threads). Godot fills that queue itself too: load_threaded_request
## and the pipelines of freshly loaded models (every one but the ubershader's) wait there.
## High priority everywhere would cure it, but loading would then take the threads a frame needs. So the priorities stay,
## and settle() empties that queue before Godot ends: it is first in, first out, so when a task of ours put in last has run,
## none is left.

## How long settle() waits: less than exit_guard.gd, which then says what was still in flight.
const SETTLE_MSEC := 6000

const Switches := preload("res://scripts/switches.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")

## --quit-settle=on|off (Diagnostic, default on): off quits as before, whatever still waits (tools/quit_soak.py compares).
static var settles := Switches.value("--quit-settle", "on") != "off"
## A wait at least this long gets a line in the log.
static var say_msec := 250
## The program is about to end (asked()): nothing changes till the game's nodes leave (quit_began()).
static var closing := false
static var quitting := false
## What the player would miss is on disk (main.gd): exit_guard.gd ends the program no sooner than that.
static var saved := false
## Where the end of the program stands, for exit_guard.gd's line.
static var stage := "the program still open"
static var _mutex := Mutex.new()
static var _in_flight := {}  # serial -> label, for tasks not yet done
static var _kept := {}  # serial -> true, those of them that have to be done (add(), not add_droppable())
static var _serial := 0
static var _t0 := 0
static var _loads := {}  # paths given to load_threaded_request
static var _last := -1  # the last task put in, for all_begun()


## WorkerThreadPool.add_task for work that has to be done even when the program is closing (a file being written). Its
## number is for WorkerThreadPool, as ever.
static func add(work: Callable, high := false, label := "") -> int:
	return _start(work, high, label, false)


## The same for work of no use to a program that is closing (models, meshes, pictures): still waiting then, it is left out.
static func add_droppable(work: Callable, high := false, label := "") -> int:
	return _start(work, high, label, true)


## The same for a frame's own work, which its owner waits for: no bookkeeping.
static func add_frame(work: Callable, high := false, label := "") -> int:
	return WorkerThreadPool.add_task(work, high, label)


static func _start(work: Callable, high: bool, label: String, droppable: bool) -> int:
	var mutex := _mutex
	var in_flight := _in_flight
	var kept := _kept
	mutex.lock()
	_serial += 1
	var serial := _serial
	in_flight[serial] = label if label != "" else "?"
	if not droppable:
		kept[serial] = true
	mutex.unlock()
	var run := func() -> void:
		if not (droppable and quitting):
			var before := JobCrumbs.begin(0, label)
			work.call()
			JobCrumbs.done(before)
		mutex.lock()
		in_flight.erase(serial)
		kept.erase(serial)
		mutex.unlock()
	return WorkerThreadPool.add_task(run, high, label)


## ResourceLoader.load_threaded_request; refused once the program is closing.
static func load_request(path: String, type := "", sub_threads := false) -> Error:
	if quitting:
		return ERR_UNAVAILABLE
	var err := ResourceLoader.load_threaded_request(path, type, sub_threads)
	if err == OK:
		_loads[path] = true
	return err


## Right before get_tree().quit() (exit_guard.gd arm()).
static func asked() -> void:
	closing = true
	_t0 = Time.get_ticks_msec()
	JobCrumbs.closing_since = _t0


## The game's nodes are leaving for good (world.gd, main.gd): from here work that is of no use any more is left out.
static func quit_began() -> void:
	quitting = settles


## What the end is at now, for exit_guard.gd's line and the stall watchdog's; with say_msec 0 (--quit-probe) each step is a line in the log.
static func step(what: String) -> void:
	stage = what
	StallWatchdog.mark(what)
	if say_msec == 0:
		print("[quit] %5d ms: %s" % [Time.get_ticks_msec() - _t0, what])


static func _loading() -> int:
	var n := 0
	for path: String in _loads.keys():
		if ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			n += 1
		else:
			_loads.erase(path)
	return n


## One look, any number of times, once the program is closing: true when no task waits for a worker any more.
static func all_begun() -> bool:
	quitting = true
	# A load can still add tasks of its own, so the last task goes in when no load is left.
	if _last < 0 and _loading() == 0:
		_last = WorkerThreadPool.add_task(func() -> void: pass, false, "last task")
	if _last < 0 or not WorkerThreadPool.is_task_completed(_last):
		return false
	WorkerThreadPool.wait_for_task_completion(_last)
	_last = -1
	return true


## The last thing before Godot ends (exit_guard.gd tree_ended, whatever closed the program): waits till no task waits for a
## worker any more. False when `limit_msec` wasn't enough.
static func settle(limit_msec := SETTLE_MSEC) -> bool:
	if not settles:
		stage = "Godot's own shutdown (--quit-settle=off)"
		return false
	quitting = true
	step("waiting for Godot's worker threads")
	var t0 := Time.get_ticks_msec()
	var had := in_flight()
	var settled := false
	while not settled and Time.get_ticks_msec() - t0 < limit_msec:
		# What the workers ask of the renderer is done here (or on its own thread): they may be waiting for it.
		RenderingServer.force_sync()
		settled = all_begun()
		if not settled:
			OS.delay_msec(1)
	var took := Time.get_ticks_msec() - t0
	if took >= say_msec or not settled:
		print("[quit] %s %d ms for the worker threads (%s)" % ["waited" if settled else "gave up after", took, had])
	step("Godot's own shutdown, " + ("no task waiting" if settled else "tasks still waiting for a worker"))
	return settled


## How many tasks that have to be done aren't yet: files being written, mostly. A model read that sticks isn't one.
static func must_finish() -> int:
	_mutex.lock()
	var n := _kept.size()
	_mutex.unlock()
	return n


## What Godot's workers still have, in words; any thread.
static func in_flight() -> String:
	var counts := {}
	_mutex.lock()
	for label: String in _in_flight.values():
		counts[label] = int(counts.get(label, 0)) + 1
	_mutex.unlock()
	var parts := PackedStringArray()
	for label: String in counts:
		parts.append("%s %d" % [label, counts[label]])
	return "tasks of ours: " + (", ".join(parts) if not parts.is_empty() else "none")
