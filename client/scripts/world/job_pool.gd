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

const Workers := preload("res://scripts/world/workers.gd")
const Switches := preload("res://scripts/switches.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const RtMarks := preload("res://scripts/debug/rt_marks.gd")

const NEAR := 0
const FAR := 1
const NATIVE_CLASS := "JobPoolNative"
## How long quit() answers the running jobs before it just joins them (exit_guard.gd ends a program that never gets on).
const QUIT_MSEC := 6000

static var mode := Switches.value("--job-pool", "on")
static var _pool: RefCounted = null  # JobPoolNative once started
static var _tried := false
## WorkerThreadPool ids already waited for (Godot frees a task at its one wait: a second is an error).
static var _waited := {}
## Ids submit() gives are the native pool's serial with POOL_BIT set, so they can never equal a WorkerThreadPool task
## id (both count up from 1). Calls route by that bit, not by the switch or whether the pool runs now: after
## quit()/set_mode() a pool id is never passed to WorkerThreadPool (counts as done), and a WorkerThreadPool id never
## goes to the pool.
const POOL_BIT := 1 << 48
static var _pooled := {}  # pool id -> the pool generation that made it (erased on release / a successful cancel)
static var _tags := {}  # pool id -> job_crumbs.gd's tag, till the job is let go
static var _gen := 0  # bumped by quit(): older pool ids belong to a pool that is gone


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
	_quit_with_tree()
	return true


## The pool stopped when the scene tree ends, whatever the main loop (main.gd's _exit_tree does it in the game; a
## test's own SceneTree has none): a job still running then, like fire()'s sound scans (perf S3), would otherwise run
## its GDScript on into the engine's teardown (the pool is only stopped when its static var goes, as the scripts are
## freed) and crash the quit. WorkerThreadPool, as before S3, is waited for there by Godot itself.
static func _quit_with_tree() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return
	var stop := Callable(load("res://scripts/world/job_pool.gd"), "quit")
	if not tree.root.tree_exiting.is_connected(stop):
		tree.root.tree_exiting.connect(stop, CONNECT_ONE_SHOT)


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
## `dh`, `decor`, `lanes`; `=cliff,lods` = iteration 9's set). pa-s3 added the leftovers the audit found still on
## Godot's pool: `io` (disk caches and file scans), `tex` (terrain/nature/icon/sprite/cloud picture reads), `snd`
## (sound bank and item sounds), `addons` (add-on creature pre-cuts), `world` (prio order, ground height ranges,
## belt stand-ins/icons/items, DH palette, planet maps).
static var render_safe := Switches.value("--render-safe-jobs", "on") != "off"
const SAFE_KINDS := ["cliff", "lods", "terrain", "prep", "dh", "decor", "lanes", "io", "tex", "snd", "addons", "world"]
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


class _Sink extends RefCounted:
	func done(_result: Variant) -> void:
		pass


static var _sink := _Sink.new()
static var _fired := PackedInt64Array()  # fire()'s jobs (a handful a session), for quit()


## A job nobody waits for (WorkerThreadPool.add_task with its id dropped): on the job threads for `kind`, freed by
## the drain once done; WorkerThreadPool as before otherwise.
static func fire(fn: Callable, lane := FAR, label := "", hold: Variant = null, kind := "") -> void:
	if safe(kind) and native():
		_fired.append(int(_pool.call("submit", JobCrumbs.run.bind(fn, JobCrumbs.queued(label), label), lane, hold, Callable(_sink, "done"))) | POOL_BIT)
	else:
		RtMarks.add_task(fn, false, label)


## Whether a task() job is done (WorkerThreadPool's is_task_completed with the switch off).
static func task_done(id: int, _kind := "") -> bool:
	return is_done(id) if _is_pool(id) else WorkerThreadPool.is_task_completed(id)


## Waits for a task() job and lets it go (WorkerThreadPool's wait_for_task_completion with the switch off).
static func task_finish(id: int, _kind := "") -> void:
	if _is_pool(id):
		finish(id)
	else:
		WorkerThreadPool.wait_for_task_completion(id)


## task_finish() for a job whose result only a game that goes on needs: when the program is closing a queued one is dropped
## (waited for, it would run here, on the main thread).
static func let_go(id: int) -> void:
	if not (Workers.quitting and cancel(id)):
		task_finish(id)


## Job threads running (0 on WorkerThreadPool).
static func threads() -> int:
	return int(_pool.call("thread_count")) if native() else 0


## Starts `fn` on a job thread (`lane` NEAR or FAR); its id. `hold` stays with the job until released
## (a Callable doesn't keep its RefCounted object alive). `label` names a WorkerThreadPool task.
static func submit(fn: Callable, lane := NEAR, label := "", hold: Variant = null) -> int:
	if native():
		var tag := JobCrumbs.queued(label)
		var id := int(_pool.call("submit", JobCrumbs.run.bind(fn, tag, label), lane, hold, Callable())) | POOL_BIT
		_pooled[id] = _gen
		_tags[id] = tag
		return id
	return Workers.add_droppable(fn, false, label)


## A pooled id whose pool is the one running now.
static func _is_pool(id: int) -> bool:
	return (id & POOL_BIT) != 0


static func _raw(id: int) -> int:
	return id & ~POOL_BIT


static func _live(id: int) -> bool:
	return _pool != null and int(_pooled.get(id, -1)) == _gen


static func is_done(id: int) -> bool:
	if _is_pool(id):
		return not _live(id) or bool(_pool.call("is_done", _raw(id)))  # (a pool stopped by quit(): nothing runs any more)
	return _waited.has(id) or WorkerThreadPool.is_task_completed(id)


## Whether the job is running now (native: taken by a job thread, not yet done; queued, done, released or unknown
## serials are not). On WorkerThreadPool: not completed yet (queued counts too: the pool can't say).
static func running(id: int) -> bool:
	if _is_pool(id):
		return _live(id) and int(_pool.call("state", _raw(id))) == 2  # JobPoolNative.STATE_RUNNING
	return not _waited.has(id) and not WorkerThreadPool.is_task_completed(id)
## Whether a job has started (running or done; native). On WorkerThreadPool always true (it can't tell).
## (far_chunks.gd: a small job still queued behind long ones is finished on the main thread instead.)
static func started(id: int) -> bool:
	if _is_pool(id):
		return not _live(id) or int(_pool.call("state", _raw(id))) != 1  # JobPoolNative.STATE_QUEUED
	return true


## Blocks until the job is done (the native pool runs a still-queued job here).
static func wait(id: int) -> void:
	if _is_pool(id):
		if _live(id):
			_serve(PackedInt64Array([id]))
			_pool.call("wait", _raw(id))
	elif not _waited.has(id):
		_waited[id] = true
		WorkerThreadPool.wait_for_task_completion(id)


## Main thread, before it blocks on running jobs: what they ask of the renderer is answered here till they are done, at most
## `limit_msec` (0: no limit). Without --render-thread separate the renderer lives on this thread, and a job asking it for
## something (looks.gd _make_timed: a shader's uniforms) would wait for this thread while this thread waits for the job.
static func _serve(ids: PackedInt64Array, limit_msec := 0) -> void:
	if OS.get_thread_caller_id() != OS.get_main_thread_id() or not RenderingServer.is_on_render_thread():
		return
	var t0 := Time.get_ticks_msec()
	for id in ids:
		while running(id) and (limit_msec <= 0 or Time.get_ticks_msec() - t0 < limit_msec):
			RenderingServer.force_sync()
			OS.delay_usec(100)


## Lets a job go here: a queued one never runs, a running one is dropped once done (native); on
## WorkerThreadPool it is waited for (once), as Godot needs.
static func release(id: int) -> void:
	if _is_pool(id):
		var live := _live(id)
		_pooled.erase(id)
		JobCrumbs.dropped(int(_tags.get(id, 0)))
		_tags.erase(id)
		if live:
			_pool.call("release", _raw(id))
	elif not _waited.erase(id):
		WorkerThreadPool.wait_for_task_completion(id)


## wait() then release().
static func finish(id: int) -> void:
	wait(id)
	release(id)


## A queued job dropped before it runs (true); false when it already ran or runs (native: dropped once
## done) or on WorkerThreadPool (which can't take a task back: release() still waits for it).
static func cancel(id: int) -> bool:
	if _live(id):
		var cancelled := bool(_pool.call("cancel", _raw(id)))
		if cancelled:
			_pooled.erase(id)  # (callers that cancel never release)
			JobCrumbs.dropped(int(_tags.get(id, 0)))
			_tags.erase(id)
		return cancelled
	return false


## --pump-budget=<usec> (500; 0 = unbounded, as before): the time ModelLibrary.poll() lets one pump run; the
## rest of the done-queue waits for the next frame.
static var pump_budget := maxi(0, int(Switches.value("--pump-budget", "500"))) if Switches.value("--pump-budget") != "off" else 0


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
		for id in _fired:
			_pooled[id] = _gen
		var ids := PackedInt64Array()
		for id: int in _pooled.keys():
			if not cancel(id):
				ids.append(id)
		_serve(ids, QUIT_MSEC)
		_fired.clear()
	_gen += 1
	if _pool != null:
		_pool.call("stop")
		_pool.call("drain", 0)
		_pool = null
		JobCrumbs.forget_queue()
		_tags.clear()


## Tests: switches the way jobs run (finish every job first); "off", "on" or a thread count.
static func set_mode(how: String) -> void:
	quit()
	_tried = false
	_waited.clear()
	_pooled.clear()
	mode = how
