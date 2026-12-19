extends SceneTree
## H1's autosave indicator (autosave_indicator.gd): Factorio 2.1.24's log lines start and end an
## autosave, a save by name doesn't count; the box shows while a log being written says so and a
## little after; only a local server's log that names the client's bridge port is taken.
##   godot --headless --audio-driver Dummy --path client -s res://tests/autosave_indicator_test.gd

const AutosaveIndicator := preload("res://scripts/ui/factorio/autosave_indicator.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

## As a headless 2.1.24 server with autosave_interval 1 wrote them.
const START := "  62.124 Info AppManager.cpp:335: Saving to _autosave1 (blocking).\n"
const DONE := "  62.207 Info AppManagerStates.cpp:2131: Saving finished\n"

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _append(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE)
	f.seek_end()
	f.store_string(text)
	f.close()


## One poll the job way, its read done and taken: the poll starts a read, the next takes it (and starts another,
## waited for so nothing is left running).
func _job_poll(ind, now: int) -> void:
	ind.poll_job(now)
	JobPool.wait(ind._job)
	ind.poll_job(now)
	JobPool.wait(ind._job)


func _init() -> void:
	check(AutosaveIndicator.scan(START, false, "") == [true, "_autosave1", 1], "an autosave starts: %s" % [AutosaveIndicator.scan(START, false, "")])
	check(AutosaveIndicator.scan(START + DONE, false, "") == [false, "_autosave1", 1], "... and finishes")
	check(AutosaveIndicator.scan("   5.0 Info AppManager.cpp:335: Saving to my-base (blocking).\n", false, "")[0] == false,
		"a save by name isn't an autosave")
	check(AutosaveIndicator.scan("  1.0 Info AppManager.cpp:335: Saving to _autosave3 (non-blocking).\n", false, "") == [true, "_autosave3", 1],
		"a non-blocking autosave too")
	check(AutosaveIndicator.scan("  9.0 Error AppManager.cpp:1: Saving failed: disk full\n", true, "_autosave1")[0] == false, "a failed save ends it")

	var dir := OS.get_environment("TEMP")
	if dir == "":
		dir = OS.get_user_data_dir()
	var path := dir.path_join("zenith-autosave-indicator-test-%d.log" % OS.get_process_id())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("   0.000 2026-11-05 16:17:59; Factorio 2.1.24\n   0.000 Program arguments: \"factorio.exe\" \"--start-server\" \"x.zip\" \"--enable-lua-udp\" \"34250\" \"--port\" \"34251\"\n")
	f.close()
	check(AutosaveIndicator.log_names_port(path, 34250) and not AutosaveIndicator.log_names_port(path, 34200),
		"a local server's log is this client's only when it names the bridge port")
	check(AutosaveIndicator.local_log_for("192.168.1.20", 34250) == "", "a server on another PC: no log")

	var ind := AutosaveIndicator.new()
	ind.log_path = func() -> String: return path
	var box: Control = ind.get_child(0)
	ind.poll(1000)
	check(not ind.saving and not box.visible, "what the log had before isn't read as now")
	_append(path, START)
	ind.poll(1250)
	check(ind.saving and box.visible and ind.save_name == "_autosave1", "the log says an autosave started: shown")
	_append(path, DONE.substr(0, 20))
	ind.poll(1500)
	check(ind.saving, "half a line is kept for the next poll")
	_append(path, DONE.substr(20))
	ind.poll(1600)
	check(not ind.saving and box.visible, "finished, still shown a moment")
	ind.poll(1250 + AutosaveIndicator.MIN_SHOW_MSEC + 100)
	check(not box.visible, "then hidden")
	_append(path, START + DONE)
	ind.poll(4000)
	check(not ind.saving and box.visible and ind.save_name == "_autosave1", "a save begun and done between two polls is still shown (the same slot again too)")
	ind.poll(4000 + AutosaveIndicator.MIN_SHOW_MSEC + 10)
	check(not box.visible, "... a moment")
	ind.log_path = func() -> String: return ""
	ind.poll(9000)
	check(not box.visible and not ind.saving, "no log, nothing shown")
	ind.free()

	# The same through the job (the default, --autosave-poll=main is the above): the log opened and read on a
	# job thread, the main thread only taking its lines.
	check(AutosaveIndicator.on_job, "the log is read on a job by default")
	var job := AutosaveIndicator.new()
	job.log_spec = func() -> String: return path
	var jbox: Control = job.get_child(0)
	_job_poll(job, 1000)
	check(not job.saving and not jbox.visible, "job: what the log had before isn't read as now")
	_append(path, START)
	_job_poll(job, 1250)
	check(job.saving and jbox.visible and job.save_name == "_autosave1", "job: the log says an autosave started: shown")
	_append(path, DONE.substr(0, 20))
	_job_poll(job, 1500)
	check(job.saving, "job: half a line is kept for the next poll")
	_append(path, DONE.substr(20))
	_job_poll(job, 1600)
	check(not job.saving and jbox.visible, "job: finished, still shown a moment")
	_job_poll(job, 1250 + AutosaveIndicator.MIN_SHOW_MSEC + 100)
	check(not jbox.visible, "job: then hidden")
	job.poll_job(5000)
	check(job._job >= 0, "job: a poll starts a read and returns at once")
	JobPool.wait(job._job)
	job.log_spec = func() -> String: return "local|192.168.1.20|34250"
	_job_poll(job, 9000)
	check(not jbox.visible and not job.saving and job._path == "", "job: a server on another PC, no log")
	job.free()

	# A local server's log through the job: main resolves the data dir (local_spec, main thread), the job only
	# opens <dir>/factorio-current.log and checks its head names this bridge port.
	var data := dir.path_join("zenith-autosave-local-%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(data)
	var local_path := data.path_join("factorio-current.log")
	var lf := FileAccess.open(local_path, FileAccess.WRITE)
	lf.store_string("   0.000 Program arguments: \"factorio.exe\" \"--start-server\" \"x.zip\" \"--enable-lua-udp\" \"34250\"\n")
	lf.close()
	var spec := AutosaveIndicator.local_spec("127.0.0.1", 34250, data)
	check(spec == "local|34250|%s" % local_path, "local spec: port and the full log path (%s)" % spec)
	check(AutosaveIndicator.local_spec("192.168.1.20", 34250, data) == "", "local spec: a server on another PC, none")
	var loc := AutosaveIndicator.new()
	loc.log_spec = func() -> String: return spec
	var lbox: Control = loc.get_child(0)
	_job_poll(loc, 1000)
	check(loc._path == local_path and not lbox.visible, "local: the log is this client's server's (%s)" % loc._path)
	_append(local_path, START)
	_job_poll(loc, 1250)
	check(loc.saving and lbox.visible, "local: the log says an autosave started: shown")
	loc.log_spec = func() -> String: return AutosaveIndicator.local_spec("localhost", 34200, data)
	_job_poll(loc, 1500)
	check(loc._path == "" and not loc.saving, "local: a log naming another bridge port isn't read")
	loc.poll_job(9000)
	var running := loc._job
	loc.free()  # _exit_tree lets the read go, no wait
	if running >= 0:
		JobPool.wait(running)
	DirAccess.remove_absolute(local_path)
	DirAccess.remove_absolute(data)
	DirAccess.remove_absolute(path)

	print("AUTOSAVE INDICATOR FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
