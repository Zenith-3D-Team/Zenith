extends SceneTree
## (--job-pool, walk-t4) JobPoolNative and job_pool.gd: start order by lane (near before far, each in submit order) on
## one thread, cancel (queued: never runs; running: dropped once done), take/drain results, on_done on the main thread,
## a GDScript Callable run on a job thread (not the main one), wait() running a still-queued job here, a job's `hold`
## kept until released and freed on the main thread (also a running job released before it ends), stop() with jobs
## running (queued dropped, running finished, threads joined; start again works), auto thread count, and job_pool.gd's
## face both ways (--job-pool=off: WorkerThreadPool). Needs the native library (the native part skips without it).
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/job_pool_test.gd

const JobPool := preload("res://scripts/world/job_pool.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")

var passes := 0
var fails := 0
var main_id := 0


## A job that waits on another job of the same 1-thread pool (run here, on the job thread).
class Waiter extends RefCounted:
	var pool: RefCounted
	var other := 0

	func run() -> Array:
		OS.delay_msec(30)  # (the other is queued behind it by then)
		pool.call("wait", other)
		return [int(pool.call("state", other)), OS.get_thread_caller_id()]


class Probe extends RefCounted:
	static var freed_on: Array = []
	var value := 0

	func work() -> int:
		OS.delay_msec(20)
		return OS.get_thread_caller_id()

	## A new Probe made on the job thread, its result (its only reference once the job is done).
	func make() -> Probe:
		var out := Probe.new()
		out.value = 3
		return out

	func slow() -> int:
		OS.delay_msec(150)
		return value

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			freed_on.append(OS.get_thread_caller_id())


func _check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL ", what)


func _initialize() -> void:
	main_id = OS.get_thread_caller_id()
	if NativeLibrary.ensure() and ClassDB.class_exists("JobPoolNative"):
		_native_checks()
	else:
		print("JOB POOL: no native library, native checks skipped")
	_face_checks("off")
	_face_checks("on")
	_render_safe_checks()
	print("JOB POOL TEST: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _wait_state(pool: RefCounted, serial: int, want: int, ms := 3000) -> bool:
	var t0 := Time.get_ticks_msec()
	while int(pool.call("state", serial)) != want and Time.get_ticks_msec() - t0 < ms:
		OS.delay_msec(1)
	return int(pool.call("state", serial)) == want


func _native_checks() -> void:
	_check(int(ClassDB.class_call_static("JobPoolNative", "auto_threads", 16)) == 6, "auto_threads(16) == 6")
	_check(int(ClassDB.class_call_static("JobPoolNative", "auto_threads", 8)) == 4, "auto_threads(8) == 4")
	_check(int(ClassDB.class_call_static("JobPoolNative", "auto_threads", 4)) == 1, "auto_threads(4) == 1")
	_check(int(ClassDB.class_call_static("JobPoolNative", "auto_threads", 2)) == 1, "auto_threads(2) == 1")

	# Order and lanes on one thread: a blocker, then far/near mixed.
	var pool: RefCounted = ClassDB.instantiate("JobPoolNative")
	_check(int(pool.call("start", 1)) == 1, "one thread started")
	var blocker := int(pool.call("submit_test", 80000, 0, 0))
	_check(_wait_state(pool, blocker, 2), "blocker running")
	var x := int(pool.call("submit_test", 0, 1, 1))
	var a := int(pool.call("submit_test", 0, 2, 0))
	var y := int(pool.call("submit_test", 0, 3, 1))
	var b := int(pool.call("submit_test", 0, 4, 0))
	var c := int(pool.call("submit_test", 0, 5, 0))
	_check(int(pool.call("queued", 0)) == 3 and int(pool.call("queued", 1)) == 2, "3 near and 2 far queued")
	# Cancel a queued one: it never runs.
	_check(bool(pool.call("cancel", c)), "a queued job cancelled")
	_check(int(pool.call("state", c)) == 0, "a cancelled job is gone")
	for s in [blocker, a, b, x, y]:
		_wait_state(pool, s, 3)  # (wait() would run a still-queued one here)
	var log: PackedInt64Array = pool.call("take_run_log")
	_check(Array(log) == [blocker, a, b, x, y], "start order blocker, near a b, far x y (got %s)" % [log])
	_check(int(pool.call("take", a)) == 2 and int(pool.call("take", y)) == 3, "take gives the results")
	_check(int(pool.call("state", a)) == 0, "a taken job is gone")
	var drained: PackedInt64Array = pool.call("drain", 0)
	_check(drained.has(blocker) and drained.has(x) and drained.has(b) and not drained.has(c), "drain lists the finished jobs kept (%s)" % [drained])
	for s in [blocker, x, b]:
		pool.call("release", s)
	_check(int(pool.call("pending")) == 0, "nothing pending after releases")

	# A GDScript Callable runs on a job thread; wait() on a queued one runs it here.
	var probe := Probe.new()
	var off_main := int(pool.call("submit", probe.work, 0, probe))
	_wait_state(pool, off_main, 3)
	var r1 := int(pool.call("take", off_main))
	_check(r1 != main_id and r1 != 0, "a Callable ran on a job thread (%d, main %d)" % [r1, main_id])
	blocker = int(pool.call("submit_test", 60000, 0, 0))
	_wait_state(pool, blocker, 2)
	var here := int(pool.call("submit", probe.work, 0, probe))
	pool.call("wait", here)
	_check(int(pool.call("take", here)) == main_id, "wait() ran a queued job on the main thread")
	pool.call("wait", blocker)
	pool.call("release", blocker)

	# on_done on the main thread, from drain(); a drain budget handles at least one job.
	pool.call("drain", 0)  # (what earlier checks left)
	var got: Array = []
	var on_done := func(result: Variant) -> void: got.append([int(result), OS.get_thread_caller_id()])
	var d1 := int(pool.call("submit", probe.work, 0, probe, on_done))
	var d2 := int(pool.call("submit", probe.work, 1, probe, on_done))
	_wait_state(pool, d1, 3)
	_wait_state(pool, d2, 3)
	pool.call("drain", 1)
	_check(got.size() >= 1, "a budget of 1 us still drains one job")
	pool.call("drain", 0)
	_check(got.size() == 2 and int(got[0][1]) == main_id and int(got[1][1]) == main_id, "on_done called on the main thread (%s)" % [got])
	_check(int(pool.call("state", d1)) == 0 and int(pool.call("state", d2)) == 0, "on_done jobs freed after drain")

	# `hold` keeps the object alive until released, and it is freed on the main thread; also when released running.
	Probe.freed_on.clear()
	var held := Probe.new()
	held.value = 7
	var h := int(pool.call("submit", held.slow, 0, held))
	_wait_state(pool, h, 2)
	var ref: WeakRef = weakref(held)
	held = null
	pool.call("release", h)  # running: dropped once done
	_check(ref.get_ref() != null, "a running job's hold alive after release")
	OS.delay_msec(200)
	_check(int(pool.call("state", h)) == 3, "the released running job finished")
	_check(ref.get_ref() != null, "its hold alive until the main thread drains it")
	pool.call("drain", 0)
	_check(ref.get_ref() == null, "freed once drained")
	_check(Probe.freed_on == [main_id], "hold freed on the main thread (%s)" % [Probe.freed_on])
	# A job's result freed on the main thread even when main lets the job go the moment it is done (the job's
	# own copy of the result must be gone by then): 200 jobs returning a new Probe, each released at once.
	Probe.freed_on.clear()
	var maker := Probe.new()
	var made_jobs := 200
	for i in made_jobs:
		var m := int(pool.call("submit", maker.make, 0, maker))
		var spin_until := Time.get_ticks_msec() + 2000
		while int(pool.call("state", m)) != 3 and Time.get_ticks_msec() < spin_until:
			pass
		pool.call("release", m)
	pool.call("drain", 0)
	var off_main_frees := Probe.freed_on.filter(func(t: int) -> bool: return t != main_id).size()
	_check(Probe.freed_on.size() == made_jobs and off_main_frees == 0,
		"results freed on main (%d of %d freed, %d on a job thread)" % [Probe.freed_on.size(), made_jobs, off_main_frees])
	maker = null

	# A job waiting on another job of a 1-thread pool: the other (queued) runs on the waiting job's thread.
	var waiter := Waiter.new()
	waiter.pool = pool
	var wj := int(pool.call("submit", waiter.run, 0, waiter))
	waiter.other = int(pool.call("submit_test", 0, 9, 1))
	var t1 := Time.get_ticks_msec()
	_wait_state(pool, wj, 3)
	var wr: Array = pool.call("take", wj)
	_check(not wr.is_empty() and int(wr[0]) == 3 and int(wr[1]) != main_id and Time.get_ticks_msec() - t1 < 2000,
		"a job waited on a queued job with 1 thread (%s)" % [wr])
	_check(int(pool.call("take", waiter.other)) == 9, "the waited-on job's result")
	waiter = null
	# Thread counts: auto and capped by an explicit --worker-threads=<n>.
	for tc in [[4, "", 1], [8, "", 4], [16, "", 6], [32, "", 6], [16, "2", 2], [8, "16", 4]]:
		Switches.set_test_args(PackedStringArray(["--worker-threads=" + tc[1]]) if tc[1] != "" else PackedStringArray())
		_check(JobPool.threads_wanted(tc[0]) == tc[2], "%d threads, --worker-threads=%s: %d job threads (got %d)" % [tc[0], tc[1], tc[2], JobPool.threads_wanted(tc[0])])
	Switches.set_test_args(PackedStringArray())

	probe = null
	pool.call("stop")

	# Quit with jobs running: 2 threads busy, 6 queued.
	var quit_pool: RefCounted = ClassDB.instantiate("JobPoolNative")
	quit_pool.call("start", 2)
	var serials: Array = []
	for i in 8:
		serials.append(int(quit_pool.call("submit_test", 100000, i, 0)))
	_wait_state(quit_pool, serials[1], 2)
	var t0 := Time.get_ticks_msec()
	quit_pool.call("stop")
	var stop_ms := Time.get_ticks_msec() - t0
	var ran: PackedInt64Array = quit_pool.call("take_run_log")
	_check(ran.size() == 2, "only the 2 running jobs ran (%s)" % [ran])
	_check(stop_ms < 1000, "stop() joined in %d ms" % stop_ms)
	_check(int(quit_pool.call("thread_count")) == 0, "no threads after stop")
	_check(int(quit_pool.call("state", serials[0])) == 3 and int(quit_pool.call("state", serials[7])) == 0, "running finished, queued dropped")
	_check(int(quit_pool.call("start", 3)) == 3, "started again with 3")
	var again := int(quit_pool.call("submit_test", 0, 42, 1))
	_check(int(quit_pool.call("take", again)) == 42, "a job after the restart")
	# The pool let go with a job still running: its destructor joins.
	quit_pool.call("submit_test", 50000, 0, 0)
	quit_pool.call("submit_test", 50000, 0, 0)
	quit_pool = null
	_check(true, "pool freed with jobs running")


## --render-safe-jobs (night-perf iteration 9): task() goes to the job threads when on (the native pool counts it),
## to WorkerThreadPool when off; task_done/task_finish follow; cliff walls' and model LODs' jobs go through task().
func _render_safe_checks() -> void:
	JobPool.set_mode("on")
	var was := JobPool.render_safe
	for safe: bool in [true, false]:
		JobPool.render_safe = safe
		var cell: Array = []
		var job := func() -> void:
			OS.delay_msec(40)
			cell.append(OS.get_thread_caller_id())
		var id := JobPool.task(job, JobPool.FAR, "job_pool_test task")
		var counted := JobPool.pending() > 0
		if JobPool.native():
			_check(counted == safe, "render_safe %s: the job threads have it: %s" % [safe, counted])
		var t0 := Time.get_ticks_msec()
		while not JobPool.task_done(id) and Time.get_ticks_msec() - t0 < 3000:
			OS.delay_msec(1)
		JobPool.task_finish(id)
		JobPool.pump()
		_check(cell.size() == 1 and int(cell[0]) != main_id, "render_safe %s: ran once off the main thread" % safe)
		_check(JobPool.pending() == 0, "render_safe %s: nothing pending after task_finish" % safe)
	JobPool.render_safe = was
	for path: String in ["res://scripts/world/cliff_wall.gd", "res://scripts/world/model_lods.gd"]:
		var src := (load(path) as GDScript).source_code
		_check(src.contains("JobPool.task(") and not src.contains("WorkerThreadPool.add_task(") and not src.contains("RtMarks.add_task("),
			"%s queues its jobs through JobPool.task" % path.get_file())
	# Iteration 10: per kind (`=terrain` moves terrain only) and every kind's jobs queued, polled and waited by kind.
	_check(JobPool._parse_kinds("on") == PackedStringArray(JobPool.SAFE_KINDS), "render-safe on: every kind")
	_check(JobPool._parse_kinds("cliff,lods") == PackedStringArray(["cliff", "lods"]), "render-safe list parsed")
	var kinds_was := JobPool.safe_kinds
	JobPool.safe_kinds = PackedStringArray(["terrain"])
	for kind: String in ["terrain", "dh"]:
		var ran: Array = []
		var tid := JobPool.task(func() -> void: ran.append(1), JobPool.NEAR, "job_pool_test kind", null, kind)
		var on_pool := JobPool.native() and JobPool.pending() > 0
		_check(on_pool == (kind == "terrain" and JobPool.native()), "render-safe=terrain: %s on the job threads: %s" % [kind, on_pool])
		var t1 := Time.get_ticks_msec()
		while not JobPool.task_done(tid, kind) and Time.get_ticks_msec() - t1 < 3000:
			OS.delay_msec(1)
		JobPool.task_finish(tid, kind)
		JobPool.pump()
		_check(ran.size() == 1 and JobPool.pending() == 0, "render-safe=terrain: %s ran once, nothing pending" % kind)
	JobPool.safe_kinds = kinds_was
	for site: Array in [["world.gd", "terrain", "terrain"], ["distant_horizon.gd", "DH chunk bake", "dh"],
			["distant_horizon.gd", "DH section mesh", "dh"], ["decoratives.gd", "decoratives", "decor"],
			["decor_sheet_baker.gd", "decor_sheet", "decor"], ["belt_lanes.gd", "belt lanes", "lanes"]]:
		var src := (load("res://scripts/world/" + site[0]) as GDScript).source_code
		var queued := src.contains('"%s", job, "%s")' % [site[1], site[2]])
		var old_way := src.contains('false, "%s")' % site[1])
		var polled := src.contains('task_done(') and src.contains('task_finish(') and src.contains(', "%s")' % site[2])
		_check(queued and polled and not old_way, "%s's %s jobs go through JobPool.task (kind %s)" % site)
	var wsrc := (load("res://scripts/world/world.gd") as GDScript).source_code
	_check(wsrc.contains('ChunkView.build_walk_worker or JobPool.safe("prep")'), "world.gd's chunk prep on the job threads with render-safe")
	# The pool stops with the scene tree, whatever the main loop: a fire() job (the sound scans) still running at a
	# test's quit ran its GDScript into the engine's teardown and crashed it (render_cleanup_perf_test on the laptop).
	if JobPool.native():
		var stop := Callable(load("res://scripts/world/job_pool.gd"), "quit")
		_check(root.tree_exiting.is_connected(stop), "the native pool quits when the scene tree ends")
		JobPool.set_mode("on")
		JobPool.native()
		_check(root.tree_exiting.is_connected(stop), "a pool started again is still stopped with the tree (once)")
		var spins: Array = []
		JobPool.fire(func() -> void: OS.delay_msec(150); spins.append(1), JobPool.FAR, "job_pool_test fire", null, "snd")
		OS.delay_msec(20)
		stop.call()  # as root's tree_exiting does: the running job finished and joined, nothing left
		_check(spins.size() == 1 and JobPool._pool == null, "the tree's end finished the running fire() job and stopped the pool")
		JobPool.set_mode("on")


func _face_checks(how: String) -> void:
	JobPool.set_mode(how)
	_check(JobPool.native() == (how != "off" and ClassDB.class_exists("JobPoolNative")), "%s: native() as asked" % how)
	var cells: Array = []  # one Array a job (no Dictionary written from several threads)
	var ids: Array = []
	for i in 6:
		var cell: Array = []
		cells.append(cell)
		var job := func() -> void:
			OS.delay_msec(5)
			cell.append(OS.get_thread_caller_id())
		ids.append(JobPool.submit(job, JobPool.FAR if i % 2 else JobPool.NEAR, "job_pool_test %d" % i))
	var t0 := Time.get_ticks_msec()
	while not ids.all(func(id: int) -> bool: return JobPool.is_done(id)) and Time.get_ticks_msec() - t0 < 3000:
		OS.delay_msec(1)
	for id: int in ids:
		JobPool.finish(id)
	var ran_on: Array = []
	for cell: Array in cells:
		ran_on.append_array(cell)
	_check(ran_on.size() == 6, "%s: every job ran (%d)" % [how, ran_on.size()])
	_check(not ran_on.has(main_id), "%s: none on the main thread" % how)
	# wait() then release(): no double wait on WorkerThreadPool.
	var w := JobPool.submit(func() -> void: OS.delay_msec(2), JobPool.NEAR, "job_pool_test wait")
	JobPool.wait(w)
	_check(JobPool.is_done(w), "%s: done after wait" % how)
	JobPool.release(w)
	JobPool.pump()
	_check(JobPool.pending() == 0, "%s: nothing pending (%d)" % [how, JobPool.pending()])
	# quit(): later jobs go to WorkerThreadPool, a hold left with the pool is freed on main.
	if JobPool.native():
		Probe.freed_on.clear()
		var kept := Probe.new()
		var k := JobPool.submit(kept.work, JobPool.NEAR, "", kept)
		kept = null
		JobPool.wait(k)  # (done, never released)
		JobPool.quit()
		_check(Probe.freed_on == [main_id], "%s: quit() freed a left hold on main (%s)" % [how, Probe.freed_on])
		_check(not JobPool.native(), "%s: no native pool after quit()" % how)
		var after := JobPool.submit(func() -> void: pass, JobPool.NEAR, "job_pool_test after quit")
		JobPool.finish(after)
		_check(true, "%s: a job after quit() ran on WorkerThreadPool" % how)
	JobPool.set_mode("on")
