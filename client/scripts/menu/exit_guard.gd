extends RefCounted
## The last resort: ends the program if it hasn't ended GRACE_MSEC after quitting began. Two things could make it stick (the
## window stops responding, and the server started from the menu waits for the client to end): the read of a model whose
## pictures are new to the disk cache, which the end waits for (model_textures.gd _made gives up now), and Godot waiting for
## its own worker threads while a task of low priority still waited for one (world/workers.gd tells how, and empties that
## queue first: tree_ended below). Whether the renderer's own thread can also stick is not known, so the guard stays. A
## normal shutdown takes well under this; the guard's thread waits until then, and is joined in tree_ended. Its line says
## what was still in flight.

const Workers := preload("res://scripts/world/workers.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const GRACE_MSEC := 8000
## Saves still being written get this long: ended in the middle of them they would be lost.
const SAVES_MSEC := 30000
## Closing on the loading screen: how long the pipelines still asked for are waited for, with a line on the screen (boot.gd).
const BOOT_MSEC := 10000

## Off for a run that looks for shutdowns that never end (--quit-probe).
static var off := false
static var _thread: Thread
## The scripts are about to end: the guard's thread must be gone before they are.
static var _done := false
## Tests: called with the reason instead of ending the program.
static var end_override := Callable()


## Called right before get_tree().quit(), once everything of ours is saved and stopped. The end comes after `grace_msec`, or
## after SAVES_MSEC while something is still being written.
static func arm(grace_msec := GRACE_MSEC) -> void:
	Workers.asked()
	if off or _thread != null or OS.has_feature("web"):
		return
	_done = false
	_thread = Thread.new()
	_thread.start(_watch.bind(grace_msec))


## Has the end of the program pass through here, whatever closed it (Exit, the window's cross, --quit-after, a script).
static func watch_tree(tree: SceneTree) -> void:
	var ended := Callable(load("res://scripts/menu/exit_guard.gd"), "tree_ended")
	if not tree.root.tree_exiting.is_connected(ended):
		tree.root.tree_exiting.connect(ended, CONNECT_ONE_SHOT)


static func tree_ended() -> void:
	Workers.saved = true  # (every node has left; a game without main.gd has nothing to save)
	if DisplayServer.get_name() != "headless" and _thread == null:
		arm()
	if not Workers.settle() and Workers.settles and not off:
		end_now("Godot's workers still have tasks waiting")
	_disarm()
	# The other script thread, when no scene stopped it (a quit during the boot that is not the Cancel or the window's X).
	StallWatchdog.stop()


## Ends the program here and now, as the guard's own thread does, with everything of ours saved. Godot's own shutdown is no
## place to go with tasks still waiting for its workers (pipelines a first start asked for: hundreds, minutes on a slow PC):
## it waited for ever, or took apart what they still used (0xC0000005 while closing). Headless there are no pipelines, and
## a test's exit code has to stay: false then, and Godot ends as usual. The exit code given to quit() is lost (a script can't
## read it): Windows reports 0, Linux and macOS a program that was killed.
static func end_now(why: String) -> bool:
	if end_override.is_valid():
		end_override.call(why)
		return true
	if DisplayServer.get_name() == "headless":
		return false
	var t0 := Time.get_ticks_msec()
	while Workers.must_finish() > 0 and Time.get_ticks_msec() - t0 < SAVES_MSEC:
		RenderingServer.force_sync()
		OS.delay_msec(5)
	printerr("[quit] ended at once: %s; %s; the exit code asked for is lost (Windows reports 0, others a kill)" % [why, Workers.in_flight()])
	OS.kill(OS.get_process_id())
	return true


## Joined, never left: Godot ends the script language right after this, and a script thread still asleep then wakes in
## freed memory (0xC0000005 while closing). A stick before this point is still cut off; one in Godot's own end after it
## isn't any more.
static func _disarm() -> void:
	if _thread == null:
		return
	_done = true
	_thread.wait_to_finish()
	_thread = null


## Whether the guard goes on waiting `took` ms after quitting began: past its time only for what would be lost.
static func _waits(took: int, msec: int) -> bool:
	return took < msec or ((not Workers.saved or Workers.must_finish() > 0) and took < SAVES_MSEC)


static func _watch(msec: int) -> void:
	var t0 := Time.get_ticks_msec()
	while not _done and _waits(Time.get_ticks_msec() - t0, msec):
		OS.delay_msec(50)
	if _done:
		return
	msec = Time.get_ticks_msec() - t0
	printerr("[quit] shutdown still running after %d ms: ended by exit_guard.gd, %s; %s; %s; %s" % [msec,
		"everything saved" if Workers.saved and Workers.must_finish() == 0 else "the last saves NOT finished", Workers.stage, Workers.in_flight(), "; ".join(JobCrumbs.lines())])
	OS.kill(OS.get_process_id())
