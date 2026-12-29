extends Node
## Leaving a world or the menu backdrop (world.gd _exit_tree): never stall the main thread waiting
## for ModelLods jobs. Already-running jobs finish in the background without touching freed world
## objects; still-queued pool jobs are cancelled off the pool; quitting drops queued work and aborts
## running LOD work cleanly.

const WorldMirror := preload("res://scripts/world/world.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Workers := preload("res://scripts/world/workers.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0
var _main_tid := 0


class SlowJob extends ModelLods.Job:
	var started := false
	var finished := false
	var ran_on := 0
	var delay_ms := 400

	func run() -> void:
		started = true
		ran_on = OS.get_thread_caller_id()
		if delay_ms > 0:
			OS.delay_msec(delay_ms)
		super.run()
		finished = true


class Blocker extends RefCounted:
	var started := false
	var release := false

	func run() -> void:
		started = true
		var t0 := Time.get_ticks_msec()
		while not release and Time.get_ticks_msec() - t0 < 5000:
			OS.delay_msec(5)


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _sphere_mesh() -> ArrayMesh:
	var sm := SphereMesh.new()
	sm.radial_segments = 16
	sm.rings = 12
	var arrays := sm.get_mesh_arrays()
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	m.set_meta(ModelLods.ARRAYS_META, [arrays])
	m.resource_name = "test_sphere"
	return m


func _make_slow_job(mesh: ArrayMesh, delay_ms: int) -> SlowJob:
	var base := ModelLods._job_for(mesh)
	var job := SlowJob.new()
	job.surfaces = base.surfaces
	job.view_lods = false
	job.delay_ms = delay_ms
	return job


func _wait_for(cond: Callable, timeout_ms := 5000) -> bool:
	var t0 := Time.get_ticks_msec()
	while not bool(cond.call()) and Time.get_ticks_msec() - t0 < timeout_ms:
		await get_tree().process_frame
	return bool(cond.call())


func _ready() -> void:
	TestEnv.isolate("model-lods-leave")
	_main_tid = OS.get_thread_caller_id()
	_run.call_deferred()


func _run() -> void:
	await _test_running_job_not_waited_on_leave()
	await _test_queued_job_cancelled_on_leave()
	await _test_quitting_drops_and_aborts()
	JobPool.quit()
	TestEnv.clean()
	print("model_lods_leave_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _test_running_job_not_waited_on_leave() -> void:
	var w := WorldMirror.new()
	add_child(w)
	await get_tree().process_frame
	var mesh := _sphere_mesh()
	var proxy := ArrayMesh.new()
	ModelLods._proxies[mesh] = proxy
	var job := _make_slow_job(mesh, 450)
	var tid := JobPool.task(job.run, JobPool.FAR, "model lods", job, "lods")
	ModelLods._running.append([tid, job, proxy, mesh])
	var started_ok: bool = await _wait_for(func() -> bool: return job.started, 5000)
	check(started_ok, "running LOD job started on a worker")
	var t0 := Time.get_ticks_msec()
	remove_child(w)
	w.free()
	var dt := Time.get_ticks_msec() - t0
	check(dt < 200 and not job.finished,
		"world._exit_tree returns without waiting for running ModelLods job (%d ms, finished=%s)" % [dt, job.finished])
	var done_ok: bool = await _wait_for(func() -> bool: return job.finished, 5000)
	check(done_ok, "background ModelLods job finished after world was freed")
	for i in 60:
		ModelLods.poll()
		if ModelLods.is_ready(proxy):
			break
		await get_tree().process_frame
	check(ModelLods.is_ready(proxy) and proxy.get_surface_count() > 0,
		"next poll commits proxy built in the background (ready=%s, surfaces=%d)" % [ModelLods.is_ready(proxy), proxy.get_surface_count()])
	ModelLods.forget_mesh(mesh)


func _test_queued_job_cancelled_on_leave() -> void:
	if not JobPool.native():
		return
	JobPool.set_mode("1")
	var blocker := Blocker.new()
	var btid := JobPool.submit(blocker.run, JobPool.NEAR, "blocker", blocker)
	var b_started: bool = await _wait_for(func() -> bool: return blocker.started, 5000)
	check(b_started, "single-thread pool blocker started")
	var mesh := _sphere_mesh()
	var proxy := ArrayMesh.new()
	ModelLods._proxies[mesh] = proxy
	var qjob := _make_slow_job(mesh, 20)
	var qtid := JobPool.task(qjob.run, JobPool.FAR, "model lods", qjob, "lods")
	ModelLods._running.append([qtid, qjob, proxy, mesh])
	check(not JobPool.started(qtid), "ModelLods job is still queued behind blocker")
	var w := WorldMirror.new()
	add_child(w)
	await get_tree().process_frame
	var t0 := Time.get_ticks_msec()
	remove_child(w)
	w.free()
	var dt := Time.get_ticks_msec() - t0
	check(dt < 150 and not qjob.started,
		"world._exit_tree cancels queued ModelLods job without running on main thread (%d ms, started=%s)" % [dt, qjob.started])
	blocker.release = true
	JobPool.finish(btid)
	var poll_ready := func() -> bool:
		ModelLods.poll()
		return ModelLods.is_ready(proxy)
	var resumed: bool = await _wait_for(poll_ready, 5000)
	check(resumed and qjob.ran_on != _main_tid,
		"cancelled queued job resumes on a worker in next poll (ready=%s, on_main=%s)" % [resumed, qjob.ran_on == _main_tid])
	ModelLods.forget_mesh(mesh)
	JobPool.set_mode("on")


func _test_quitting_drops_and_aborts() -> void:
	var prev_quitting := Workers.quitting
	var mesh := _sphere_mesh()
	var proxy := ArrayMesh.new()
	ModelLods._proxies[mesh] = proxy
	var qjob := _make_slow_job(mesh, 0)
	ModelLods._queue.append([qjob, proxy, mesh])
	var w := WorldMirror.new()
	add_child(w)
	await get_tree().process_frame
	Workers.quitting = true
	remove_child(w)
	w.free()
	check(ModelLods._queue.is_empty(), "quitting clears queued ModelLods jobs on world exit (left=%d)" % ModelLods._queue.size())
	var abort_job := _make_slow_job(mesh, 0)
	abort_job.run()
	check(abort_job.indices.is_empty(), "Job.run aborts early when Workers.quitting is set (indices=%d)" % abort_job.indices.size())
	Workers.quitting = prev_quitting
	ModelLods._queue.clear()
	ModelLods.forget_mesh(mesh)
