extends RefCounted
## Render-thread marks (stutter probe only, render thread on its own): where the render thread spends its time
## in a frame, to find what makes it stall (night-perf iteration 9: the 50-1300 ms waits near far-merge installs).
##
## `mark(name)` queues a stamp on the render thread (call_on_render_thread) from any thread. The render thread
## runs its command queue in order, so the time between a mark's queueing (or the previous mark's run, if later)
## and its run is the render thread's work on the commands queued just before it: a mark after each step of an
## install gives that step's render-thread cost without making any thread wait. `draw_q` is marked as the frame's
## draw is queued (frame_pre_draw) and `draw` as the next frame starts: `draw`'s cost is the render thread's draw
## (frame_post_draw can't time it: with the render thread on its own Godot emits it deferred, on the main thread).
## Nothing is kept unless `on` (set by the stutter probe).

const Workers := preload("res://scripts/world/workers.gd")

static var on := false
## A frame whose biggest mark cost is at least this keeps its whole sequence (`rtm_seq`).
const SEQ_MS := 20.0
## [name, queued usec, ran usec (0 until it has), main-thread step usec or -1]; shared with the render thread.
static var _list: Array = []
static var _mutex := Mutex.new()
## The last mark's run (usec), across frames.
static var _last_ran := 0


## Queues mark `name` on the render thread; `main_usec` (optional) is the main thread's time for the step.
static func mark(name: StringName, main_usec := -1) -> void:
	if not on:
		return
	var e := [name, Time.get_ticks_usec(), 0, main_usec]
	var mutex := _mutex
	_mutex.lock()
	_list.append(e)
	_mutex.unlock()
	var fn := func() -> void:
		var t := Time.get_ticks_usec()
		mutex.lock()
		e[2] = t
		mutex.unlock()
	RenderingServer.call_on_render_thread(fn)


## frame_pre_draw (main thread, as the draw is queued): `draw_q`, the render thread's work on the frame's commands
## queued after the last mark; it runs just before the draw.
static func draw_queued() -> void:
	mark(&"draw_q")


## The next frame's start (SceneTree.process_frame, main thread): `draw`, which runs once the render thread has
## drawn the last frame, so its cost is that draw's time from here on (the render thread's draw, when it is
## still drawing as the main thread starts the next frame; with the GPU's frame waits in it).
static func frame_started() -> void:
	mark(&"draw")


## Adds the marks that ran since the last call to the probe's phases: `rtm` {name: render-thread ms summed},
## `rtm_n` marks, `rtm_max` [name, ms] the biggest.
static func phase(out: Dictionary) -> void:
	if not on:
		return
	_mutex.lock()
	var ran: Array = []
	var left: Array = []
	for e: Array in _list:
		if int(e[2]) > 0:
			ran.append(e)
		else:
			left.append(e)
	_list = left
	_mutex.unlock()
	if ran.is_empty():
		return
	ran.sort_custom(func(a: Array, b: Array) -> bool: return int(a[2]) < int(b[2]))
	var sums := {}
	var best := ["", 0.0]
	var seq: Array = []
	var t0 := int(ran[0][1])
	for x: Array in ran:
		var cost := maxi(int(x[2]) - maxi(_last_ran, int(x[1])), 0) / 1000.0
		_last_ran = maxi(_last_ran, int(x[2]))
		sums[x[0]] = snappedf(float(sums.get(x[0], 0.0)) + cost, 0.01)
		if cost > float(best[1]):
			best = [str(x[0]), snappedf(cost, 0.01)]
		seq.append([str(x[0]), snappedf(cost, 0.01), snappedf((int(x[1]) - t0) / 1000.0, 0.01), snappedf((int(x[2]) - t0) / 1000.0, 0.01)])
	out["rtm"] = sums
	out["rtm_n"] = ran.size()
	out["rtm_max"] = best
	if float(best[1]) >= SEQ_MS:
		out["rtm_seq"] = seq  # a stall: every mark in run order [name, cost, queued, ran] (ms from the first's queueing)


## Godot's WorkerThreadPool tasks that ran ON the render thread (stock Godot 4.7.2: its render pump, waiting for
## commands, runs the pool's next task, and every draw waits until it returns): [label, usec] since the last look.
static var _rt_jobs: Array = []


## workers.gd add_droppable (what comes through here is of no use to a closing program), and while `on` the task notes
## when it ran on the render thread and for how long.
static func add_task(fn: Callable, high := false, label := "") -> int:
	if not on:
		return Workers.add_droppable(fn, high, label)
	var mutex := _mutex
	var jobs := _rt_jobs
	var name := label if label != "" else "?"
	var wrapped := func() -> void:
		var t := Time.get_ticks_usec()
		var on_rt := RenderingServer.is_on_render_thread()
		fn.call()
		if on_rt:
			mutex.lock()
			jobs.append([name, Time.get_ticks_usec() - t])
			mutex.unlock()
	return Workers.add_droppable(wrapped, high, label)


## The frame's `rt_jobs` {label: ms} (tasks that finished on the render thread since the last call) and `rt_jobs_n`.
static func jobs_phase(out: Dictionary) -> void:
	if not on:
		return
	_mutex.lock()
	var got := _rt_jobs.duplicate()
	_rt_jobs.clear()
	_mutex.unlock()
	if got.is_empty():
		return
	var sums := {}
	for j: Array in got:
		sums[j[0]] = snappedf(float(sums.get(j[0], 0.0)) + int(j[1]) / 1000.0, 0.01)
	out["rt_jobs"] = sums
	out["rt_jobs_n"] = got.size()
