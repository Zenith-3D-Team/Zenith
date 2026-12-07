extends RefCounted
## Zenith's own job threads (walk-stutter plan, design point 1): the GDScript face of JobPoolNative
## (client/native/belt_sim/src/job_pool_native.h), with the same calls whichever way it runs.
##
## Why: with the render thread on its own, Godot 4.7.2's render thread is a task of WorkerThreadPool that,
## waiting for commands, takes the pool's next ordinary task: a 50-300 ms model read picked up that way
## held every draw until it returned. Jobs here run on the native pool's own std::threads
## (clamp(logical cores - 4, 1, 6)), which Godot never runs its pump on. Godot's own tasks keep its pool,
## and so does the belt job (belt_mv.gd): belts never queue behind these.
##
## Two lanes: NEAR (what the view waits for: model reads) before FAR (cache trims, remnants). A job's
## inputs are immutable snapshots (packed arrays, or an object main leaves alone until the job is done,
## like model_library.gd's Load), never live Dictionaries, Resources or nodes main still uses. A job runs
## with no arguments, as a WorkerThreadPool task would: pure CPU work, files, Image, GLTFDocument on its
## own state; no scene tree, no RenderingServer reads, no waiting on the main thread. Its Callable, its
## `hold` and its result are let go on the main thread (release()/finish()/pump()), never on a job thread
## or inside a wait, so nothing renderer-owned is freed there by the pool (the 0.3.1 hang).
##
## --job-pool=off: every job on WorkerThreadPool exactly as before (add_task, is_task_completed,
## wait_for_task_completion). --job-pool=<n>: n job threads. Without the native library: as off.

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const RtMarks := preload("res://scripts/debug/rt_marks.gd")

const NEAR := 0
const FAR := 1
const NATIVE_CLASS := "JobPoolNative"

static var mode := Switches.value("--job-pool", "on")
static var _pool: RefCounted = null  # JobPoolNative once started
static var _tried := false
## WorkerThreadPool ids already waited for (Godot frees a task at its one wait: a second is an error).
static var _waited := {}


## True when jobs go to the native pool (started at the first ask, on the main thread).
static func native() -> bool:
	if _pool != null:
		return true
	if _tried:
		return false
	_tried = true
	if mode == "off" or not NativeLibrary.ensure() or not ClassDB.class_exists(NATIVE_CLASS):
		return false
	_pool = ClassDB.instantiate(NATIVE_CLASS)
	_pool.call("start", threads_wanted())
	return true


## Job threads asked for: --job-pool=<n>, else clamp(logical cores - 4, 1, 6) (4c/4t: 1, 8 threads: 4, 16 or
## more: 6), no more than an explicit --worker-threads=<n> (Settings: small PCs) asks.
static func threads_wanted(cores := -1) -> int:
	if mode.is_valid_int() and int(mode) > 0:
		return int(mode)
	if cores <= 0:
		cores = OS.get_processor_count()
	var n := clampi(cores - 4, 1, 6)
	var cap := Switches.value("--worker-threads").strip_edges()
	if cap.is_valid_int() and int(cap) > 0:
		n = mini(n, int(cap))
	return n


## --render-safe-jobs (default on; `=off` = Godot's WorkerThreadPool as before): jobs Godot's render thread must
## not take go on these threads (task/task_done/task_finish). Stock Godot 4.7.2's render pump, while it waits for
## commands, runs WorkerThreadPool's next task, and every draw waits until it returns: night-perf iteration 9 caught
## 41, 277 and 897 ms render waits right after a cliff wall or model LOD job was queued (rt_marks.gd `rt_jobs`).
## Iteration 10 moved the rest `rt_jobs` still saw there: world.gd's terrain and chunk prep, Distant Horizon's section
## meshes and chunk bakes, decoratives and their sheets, belt lanes (pure CPU on their own snapshots; meshes made on
## the job as far merges are). `=on` all, `=off` none, or a comma list of kinds (`cliff`, `lods`, `terrain`, `prep`,
## `dh`, `decor`, `lanes`; `=cliff,lods` = iteration 9's set).
static var render_safe := Switches.value("--render-safe-jobs", "on") != "off"
const SAFE_KINDS := ["cliff", "lods", "terrain", "prep", "dh", "decor", "lanes"]
static var safe_kinds := _parse_kinds(Switches.value("--render-safe-jobs", "on"))


static func _parse_kinds(v: String) -> PackedStringArray:
	if v == "on" or v == "off" or v.strip_edges() == "":
		return PackedStringArray(SAFE_KINDS)
	var out := PackedStringArray()
	for k in v.split(",", false):
		out.append(k.strip_edges())
	return out


## Whether jobs of `kind` go on the job threads (--render-safe-jobs on and the kind in its list; "" = any kind).
static func safe(kind := "") -> bool:
	return render_safe and (kind == "" or kind in safe_kinds)


## A job the render thread must not run: on the job threads (--render-safe-jobs, for `kind`), else WorkerThreadPool
## as before. task_done/task_finish are asked with the same kind.
static func task(fn: Callable, lane := FAR, label := "", hold: Variant = null, kind := "") -> int:
	if safe(kind):
		return submit(fn, lane, label, hold)
	return RtMarks.add_task(fn, false, label)


## Whether a task() job is done (WorkerThreadPool's is_task_completed with the switch off).
static func task_done(id: int, kind := "") -> bool:
	return is_done(id) if safe(kind) else WorkerThreadPool.is_task_completed(id)


## Waits for a task() job and lets it go (WorkerThreadPool's wait_for_task_completion with the switch off).
static func task_finish(id: int, kind := "") -> void:
	if safe(kind):
		finish(id)
	else:
		WorkerThreadPool.wait_for_task_completion(id)


## Job threads running (0 on WorkerThreadPool).
static func threads() -> int:
	return int(_pool.call("thread_count")) if native() else 0


## Starts `fn` on a job thread (`lane` NEAR or FAR); its id. `hold` stays with the job until released
## (a Callable doesn't keep its RefCounted object alive). `label` names a WorkerThreadPool task.
static func submit(fn: Callable, lane := NEAR, label := "", hold: Variant = null) -> int:
	if native():
		return int(_pool.call("submit", fn, lane, hold, Callable()))
	return WorkerThreadPool.add_task(fn, false, label)


static func is_done(id: int) -> bool:
	if native():
		return bool(_pool.call("is_done", id))
	return _waited.has(id) or WorkerThreadPool.is_task_completed(id)


## Whether the job is running now (native: taken by a job thread, not yet done; queued, done, released or unknown
## serials are not). On WorkerThreadPool: not completed yet (queued counts too: the pool can't say).
static func running(id: int) -> bool:
	if native():
		return int(_pool.call("state", id)) == 2  # JobPoolNative.STATE_RUNNING
	return not _waited.has(id) and not WorkerThreadPool.is_task_completed(id)
## Whether a job has started (running or done; native). On WorkerThreadPool always true (it can't tell).
## (far_chunks.gd: a small job still queued behind long ones is finished on the main thread instead.)
static func started(id: int) -> bool:
	if native():
		return int(_pool.call("state", id)) != 1  # JobPoolNative.STATE_QUEUED
	return true


## Blocks until the job is done (the native pool runs a still-queued job here).
static func wait(id: int) -> void:
	if native():
		_pool.call("wait", id)
	elif not _waited.has(id):
		_waited[id] = true
		WorkerThreadPool.wait_for_task_completion(id)


## Lets a job go here: a queued one never runs, a running one is dropped once done (native); on
## WorkerThreadPool it is waited for (once), as Godot needs.
static func release(id: int) -> void:
	if native():
		_pool.call("release", id)
	elif not _waited.erase(id):
		WorkerThreadPool.wait_for_task_completion(id)


## wait() then release().
static func finish(id: int) -> void:
	wait(id)
	release(id)


## A queued job dropped before it runs (true); false when it already ran or runs (native: dropped once
## done) or on WorkerThreadPool (which can't take a task back: release() still waits for it).
static func cancel(id: int) -> bool:
	if native():
		return bool(_pool.call("cancel", id))
	return false


## Main thread, once a frame: the done-queue drained within `budget_usec` (on_done jobs applied, cancelled
## ones freed here); the ids of finished jobs kept for release().
static func pump(budget_usec := 0) -> PackedInt64Array:
	if _pool == null:
		return PackedInt64Array()
	return _pool.call("drain", budget_usec)


## Queued, running and finished-not-released jobs (native), else 0.
static func pending() -> int:
	return int(_pool.call("pending")) if _pool != null else 0


## Quit: queued jobs dropped, running ones finished, the threads joined (main.gd _exit_tree).
## Later submits go to WorkerThreadPool; the pool's jobs and their holds are freed here.
static func quit() -> void:
	if _pool != null:
		_pool.call("stop")
		_pool.call("drain", 0)
		_pool = null


## Tests: switches the way jobs run (finish every job first); "off", "on" or a thread count.
static func set_mode(how: String) -> void:
	quit()
	_tried = false
	_waited.clear()
	mode = how
