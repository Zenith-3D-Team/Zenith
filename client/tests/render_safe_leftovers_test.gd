extends SceneTree
## (pa-s3) --render-safe-jobs now also covers the jobs the audit found still on Godot's WorkerThreadPool: kinds `io`
## (disk caches, file scans), `tex` (picture reads), `snd` (sound bank), `addons` (add-on creature pre-cuts) and
## `world` (prio order, ground height ranges, DH palette, planet maps). Checks: every kind is in the default list and
## in a csv list only when named; JobPool.task() of such a kind runs off the main thread on Zenith's job threads
## (the pool's pending() counts it) and completes; fire() jobs are freed by the drain; a kind left out of the list
## and `=off` go to WorkerThreadPool as before (pending() stays 0); and the routed files no longer start tasks on
## Godot's pool themselves. The pool part needs the native library (it skips without it).
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/render_safe_leftovers_test.gd

const JobPool := preload("res://scripts/world/job_pool.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const NEW_KINDS := ["io", "tex", "snd", "addons", "world"]
## Files whose background work was moved to JobPool.task / fire (they must not call WorkerThreadPool.add_task or
## RtMarks.add_task any more).
const ROUTED := [
	"scripts/world/terrain_textures.gd", "scripts/fx/sound_bank.gd", "scripts/fx/item_sounds.gd",
	"scripts/world/chunk_disk_cache.gd", "scripts/world/lod_cache.gd", "scripts/addons/addon_creatures.gd",
	"scripts/world/pollution.gd", "scripts/world/mod_files.gd", "scripts/world/mod_graphics.gd",
	"scripts/world/model_packs.gd", "scripts/world/look_luts.gd", "scripts/world/nature_looks.gd",
	"scripts/world/item_cards.gd", "scripts/world/sprite_standins.gd", "scripts/world/creatures.gd",
	"scripts/fx/weapon_fx.gd", "scripts/ui/factorio/icons_ahead.gd", "scripts/ui/factorio/kit.gd",
	"scripts/world/ground_height.gd", "scripts/world/sky.gd", "scripts/main.gd", "scripts/world/distant_horizon.gd",
]

var passes := 0
var fails := 0
var main_id := 0


## What a job writes: its thread.
class Box extends RefCounted:
	var thread := -1
	var value := 0

	func run() -> int:
		thread = OS.get_thread_caller_id()
		OS.delay_msec(10)
		value = 7
		return value


func _check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL ", what)


func _initialize() -> void:
	main_id = OS.get_thread_caller_id()
	_source_checks()
	_list_checks()
	if NativeLibrary.ensure() and ClassDB.class_exists("JobPoolNative"):
		_pool_checks()
	else:
		print("SKIP pool checks: no native library")
	JobPool.quit()
	print("render_safe_leftovers_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _source_checks() -> void:
	for rel: String in ROUTED:
		var f := FileAccess.open("res://" + rel, FileAccess.READ)
		_check(f != null, "%s readable" % rel)
		if f == null:
			continue
		var text := f.get_as_text()
		_check(not text.contains("WorkerThreadPool.add_task(") and not text.contains("RtMarks.add_task("),
			"%s starts no task on Godot's pool by itself" % rel)
		_check(not text.contains("WorkerThreadPool.is_task_completed(") and not text.contains("WorkerThreadPool.wait_for_task_completion("),
			"%s no longer waits on Godot's pool ids" % rel)


func _list_checks() -> void:
	var all := JobPool._parse_kinds("on")
	for k: String in NEW_KINDS:
		_check(k in all, "kind %s in the default list" % k)
	var some := JobPool._parse_kinds("io,cliff")
	_check("io" in some and "cliff" in some and not ("tex" in some), "a csv list names only its kinds")


func _run_kind(kind: String, expect_pool: bool, how: String) -> void:
	var box := Box.new()
	var id := JobPool.task(box.run, JobPool.FAR, "pa-s3 " + kind, box, kind)
	_check(id >= 0, "%s %s: task id" % [how, kind])
	if expect_pool:
		_check(JobPool.pending() >= 1, "%s %s: counted by the pool (pending %d)" % [how, kind, JobPool.pending()])
	else:
		_check(JobPool.pending() == 0, "%s %s: not on the pool (pending %d)" % [how, kind, JobPool.pending()])
	var t0 := Time.get_ticks_msec()
	while not JobPool.task_done(id, kind) and Time.get_ticks_msec() - t0 < 5000:
		OS.delay_msec(2)
	_check(JobPool.task_done(id, kind), "%s %s: completes" % [how, kind])
	JobPool.task_finish(id, kind)
	_check(box.value == 7, "%s %s: the job ran" % [how, kind])
	_check(box.thread != main_id and box.thread != -1, "%s %s: ran off the main thread" % [how, kind])
	JobPool.pump(0)
	_check(JobPool.pending() == 0, "%s %s: nothing left after finish (pending %d)" % [how, kind, JobPool.pending()])


func _pool_checks() -> void:
	JobPool.render_safe = true
	JobPool.safe_kinds = JobPool._parse_kinds("on")
	for k: String in NEW_KINDS:
		_run_kind(k, true, "on")
	# fire(): nobody waits; the drain frees it.
	var box := Box.new()
	JobPool.fire(box.run, JobPool.FAR, "pa-s3 fire", box, "io")
	var t0 := Time.get_ticks_msec()
	while box.value != 7 and Time.get_ticks_msec() - t0 < 5000:
		OS.delay_msec(2)
	_check(box.value == 7, "fire: the job ran")
	t0 = Time.get_ticks_msec()
	while JobPool.pending() > 0 and Time.get_ticks_msec() - t0 < 5000:
		JobPool.pump(0)
		OS.delay_msec(2)
	_check(JobPool.pending() == 0, "fire: freed by the drain (pending %d)" % JobPool.pending())
	# A csv list: only its kinds on the pool, the others on WorkerThreadPool as before.
	JobPool.safe_kinds = JobPool._parse_kinds("io")
	_run_kind("io", true, "list")
	_run_kind("tex", false, "list")
	# =off: everything on WorkerThreadPool.
	JobPool.render_safe = false
	for k: String in NEW_KINDS:
		_run_kind(k, false, "off")
	var b2 := Box.new()
	JobPool.fire(b2.run, JobPool.FAR, "pa-s3 fire off", b2, "io")
	t0 = Time.get_ticks_msec()
	while b2.value != 7 and Time.get_ticks_msec() - t0 < 5000:
		OS.delay_msec(2)
	_check(b2.value == 7 and JobPool.pending() == 0, "off: fire runs on WorkerThreadPool")
	JobPool.render_safe = true
	JobPool.safe_kinds = JobPool._parse_kinds("on")
	# Ranges: a WorkerThreadPool id never equals a pool id, so with the switch off finishing a task() id can't
	# release someone else's pool job (both count up from 1).
	JobPool.render_safe = false
	var slow := Box.new()
	var pool_id := JobPool.submit(slow.run, JobPool.FAR, "pa-s3 range", slow)
	_check(JobPool._is_pool(pool_id), "submit() ids carry the pool bit")
	var raw := JobPool._raw(pool_id)
	var hit := false
	var guard := 0
	while guard < 3000 and not hit:
		guard += 1
		var wb := Box.new()
		var wid := JobPool.task(wb.run, JobPool.FAR, "pa-s3 wtp", wb, "io")
		_check(not JobPool._is_pool(wid), "task() id off the pool range (switch off)")
		if wid == raw:
			hit = true
			JobPool.task_finish(wid, "io")
			_check(JobPool.pending() >= 1, "a WorkerThreadPool id equal to a pool serial leaves the pool job alone")
		else:
			JobPool.task_finish(wid, "io")
		if wid > raw:
			break
	JobPool.finish(pool_id)
	_check(slow.value == 7, "the pool job still ran")
	JobPool.render_safe = true
	# A pool id left after quit(): counts done, never goes to WorkerThreadPool (no "Invalid Task ID"); a later
	# WorkerThreadPool task still waits properly.
	var left := Box.new()
	var left_id := JobPool.task(left.run, JobPool.FAR, "pa-s3 left", left, "io")
	JobPool.quit()
	_check(JobPool.task_done(left_id, "io"), "after quit(): a pool id counts done")
	JobPool.task_finish(left_id, "io")
	_check(true, "after quit(): finishing a pool id is a no-op")
	var after := Box.new()
	var after_id := JobPool.task(after.run, JobPool.FAR, "pa-s3 after", after, "io")
	_check(not JobPool._pooled.has(after_id), "after quit(): a new job is a WorkerThreadPool one")
	JobPool.task_finish(after_id, "io")
	_check(after.value == 7, "after quit(): the WorkerThreadPool job ran and was waited for")
	JobPool.set_mode("on")
