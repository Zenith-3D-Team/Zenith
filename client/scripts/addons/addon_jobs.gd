extends RefCounted
## (1.96) api.jobs: an add-on's background work on Zenith's own job threads (job_pool.gd's FAR lane), not on
## Godot's WorkerThreadPool. Why: with the render thread on its own, Godot's render thread is a task of that
## pool and, waiting for commands, takes the pool's next ordinary task; an add-on's 40-300 ms job picked up
## that way holds every draw until it returns. Zenith's job threads never run Godot's pump.
##
##   var id: int = api.jobs.run(my_job)   # my_job: a Callable with no arguments (bind() what it needs)
##   if api.jobs.is_done(id):             # each frame (or api.jobs.wait(id) to block)
##       var out = api.jobs.result(id)    # what my_job returned
##       api.jobs.release(id)             # always, once the add-on is done with the job
##
## A job runs off the main thread: pure CPU work, files, Image, its own data; no scene tree, no
## RenderingServer reads, no waiting on the main thread, no live Dictionaries/Resources/nodes main still
## changes (give it copies or packed arrays). Its Callable and result are let go on the main thread (in
## release(), or the pool's next drain for one released while running), never on a job thread.
## Jobs run behind Zenith's own view work (FAR lane), in the order asked within it.
## --job-pool=off (or no native library: Linux, macOS, ARM64): every job on WorkerThreadPool as before.
## Ids are this add-on's own (1, 2, 3...), whichever way jobs run. Main thread only.
## Switching the add-on off lets every job go: queued ones never run, running ones are waited for.

const JobPool := preload("res://scripts/world/job_pool.gd")


## One job: the add-on's Callable, its result once it ran. The pool holds it (hold) while it runs.
class Job:
	extends RefCounted
	var fn: Callable
	var label := ""
	var pool_id := -1
	var result: Variant = null
	var ran := false

	func run() -> void:
		result = fn.call()
		ran = true


var _api  # addon_api.gd
var _jobs := {}  # add-on's id -> Job
var _next := 1


func _init(api = null) -> void:
	_api = api


## Starts `fn` (a Callable with no arguments; its return value is the result) on a job thread; its id.
## `label` names the job in profiles (defaults to the add-on's id). -1 for a Callable that isn't valid.
func run(fn: Callable, label := "") -> int:
	if not fn.is_valid():
		return -1
	var job := Job.new()
	job.fn = fn
	job.label = label if label != "" else "add-on %s job" % (str(_api.id) if _api != null else "?")
	job.pool_id = JobPool.submit(job.run, JobPool.FAR, job.label, job)
	var id := _next
	_next += 1
	_jobs[id] = job
	return id


## The job ran (false for an id released or never given).
func is_done(id: int) -> bool:
	var job: Job = _jobs.get(id)
	return job != null and JobPool.is_done(job.pool_id)


## The job's result once done, else null.
func result(id: int) -> Variant:
	var job: Job = _jobs.get(id)
	if job == null or not JobPool.is_done(job.pool_id):
		return null
	return job.result


## Blocks until the job is done (a job still queued runs here, on the main thread); its result. Null for an
## id released or never given. Keep waits for jobs that are nearly done: the frame waits too.
func wait(id: int) -> Variant:
	var job: Job = _jobs.get(id)
	if job == null:
		return null
	JobPool.wait(job.pool_id)
	return job.result


## Lets the job go: one still queued never runs, a running one is dropped once done; its result is freed
## here (main thread). The id is unknown from then on. Call it for every job, done or not.
func release(id: int) -> void:
	var job: Job = _jobs.get(id)
	if job == null:
		return
	_jobs.erase(id)
	var done := JobPool.is_done(job.pool_id)
	JobPool.release(job.pool_id)
	if done:
		job.result = null
	# (a running one's result goes with the pool's hold, freed by its drain on the main thread)


## Jobs asked for and not released yet.
func pending() -> int:
	return _jobs.size()


## True when jobs run on Zenith's own job threads; false on WorkerThreadPool (--job-pool=off, no native library).
func threaded() -> bool:
	return JobPool.native()


## The add-on was switched off: queued jobs dropped, running ones waited for (they run its code), all let go.
func _release_all() -> void:
	for id: int in _jobs.keys():
		var job: Job = _jobs[id]
		if not JobPool.cancel(job.pool_id):
			JobPool.wait(job.pool_id)
		JobPool.release(job.pool_id)
		job.result = null
	_jobs.clear()
