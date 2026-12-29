extends RefCounted
## A thread that notices the main thread standing still (no new frame for STALL_SEC) and says in the
## log where it last was: the crumb the main thread left (mark()), e.g. a step of main.gd's start, a
## part of world.gd's frame, or "frame end" (every script of the frame done: then the engine itself,
## drawing or the GPU, is what waits). Written for a start that hung after the add-ons with nothing in
## the log; the log flushes each line, so the line is there even if the window is then closed.
## A program that is closing says it after JobCrumbs.CLOSING_SAY_MSEC already, with what every job thread is doing
## (job_crumbs.gd): the end waits for some of them.
## Once it moves again a second line names the steps it stood in longest (every one of STEP_MSEC or more).
## --stall-watchdog=off: no thread. --stall-watchdog=<seconds>: the wait before it speaks (default 5).

const Switches := preload("res://scripts/switches.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")

const STALL_SEC := 5.0
const REPEAT_SEC := 15.0
const STEP_MSEC := 200
const STEPS := 64
const STEPS_SAID := 8

static var crumb := "start"
static var _thread: Thread
static var _quit := false
static var _wait_sec := STALL_SEC
static var _at := 0  # when the main thread left its crumb
static var _slow: Array = []  # [msec it lasted, when it ended, crumb], the last STEPS of STEP_MSEC or more
static var _slow_mutex := Mutex.new()


## The main thread's whereabouts, for the watchdog's line (cheap: one string and the time kept).
static func mark(where: String) -> void:
	var now := Time.get_ticks_msec()
	if _at > 0 and now - _at >= STEP_MSEC:
		_slow_mutex.lock()
		_slow.append([now - _at, now, crumb])
		if _slow.size() > STEPS:
			_slow.remove_at(0)
		_slow_mutex.unlock()
	crumb = where
	_at = now


## The steps that ended after `since` (Time.get_ticks_msec), the longest first, as the log's line says them ("" for none).
static func slow_steps(since: int) -> String:
	_slow_mutex.lock()
	var steps := _slow.filter(func(s: Array) -> bool: return int(s[1]) > since)
	_slow_mutex.unlock()
	steps.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) > int(b[0]))
	var said := PackedStringArray()
	for s: Array in steps.slice(0, STEPS_SAID):
		said.append("%s %.1f s" % [s[2], int(s[0]) / 1000.0])
	return ", ".join(said)


static func start() -> void:
	if _thread != null:
		return
	for arg in Switches.args():
		if arg == "--stall-watchdog=off":
			return
		if arg.begins_with("--stall-watchdog=") and arg.get_slice("=", 1).is_valid_float():
			_wait_sec = maxf(1.0, float(arg.get_slice("=", 1)))
	_quit = false
	_thread = Thread.new()
	_thread.start(_watch, Thread.PRIORITY_LOW)


static func stop() -> void:
	if _thread == null:
		return
	_quit = true
	_thread.wait_to_finish()
	_thread = null


static func _watch() -> void:
	var last_frame := Engine.get_process_frames()
	var since := Time.get_ticks_msec()
	var told := 0.0
	var closing_told := 0
	while not _quit:
		OS.delay_msec(250)
		var frame := Engine.get_process_frames()
		var now := Time.get_ticks_msec()
		if JobCrumbs.closing_since > 0 and now - JobCrumbs.closing_since >= JobCrumbs.CLOSING_SAY_MSEC and (closing_told == 0 or now - closing_told >= JobCrumbs.CLOSING_REPEAT_MSEC):
			closing_told = now
			print("[quit] closing for %.1f s, the main thread at: %s\n[quit]   %s" % [(now - JobCrumbs.closing_since) / 1000.0, crumb,
				"\n[quit]   ".join(JobCrumbs.lines())])
		if frame != last_frame:
			if told > 0.0:
				print("[stall-watchdog] the main thread moved again after %.1f s (frame %d)" % [(now - since) / 1000.0, frame])
				var steps := slow_steps(since)
				if steps != "":
					print("[stall-watchdog] it stood longest at: %s" % steps)
			last_frame = frame
			since = now
			told = 0.0
			continue
		var stood := (now - since) / 1000.0
		if stood >= _wait_sec and (told == 0.0 or stood - told >= REPEAT_SEC):
			told = stood
			print("[stall-watchdog] no new frame for %.0f s (frame %d), the main thread last at: %s" % [stood, frame, crumb])

