extends SceneTree
## The stall watchdog (scripts/debug/stall_watchdog.gd) says where the main thread stands when frames
## stop: a 2.5 s block after a crumb must be reported with that crumb, and the thread must stop.
## godot --headless --audio-driver Dummy --path client --script res://tests/stall_watchdog_test.gd -- --stall-watchdog=1

const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")

var _frames := 0


func _initialize() -> void:
	StallWatchdog.start()


func _process(_delta: float) -> bool:
	_frames += 1
	if _frames == 3:
		StallWatchdog.mark("test: blocking")
		OS.delay_msec(2500)
		StallWatchdog.mark("test: after")
		OS.delay_msec(300)
		StallWatchdog.mark("test: over")
		var steps := StallWatchdog.slow_steps(0)
		if not (steps.begins_with("test: blocking 2.5 s") and steps.contains("test: after 0.3 s")) or StallWatchdog.slow_steps(Time.get_ticks_msec() + 1) != "":
			push_error("STALL_WATCHDOG_TEST FAIL: the steps it stood in: %s" % steps)
			quit(1)
	if _frames == 8:
		StallWatchdog.stop()
		print("STALL_WATCHDOG_TEST done")
		return true
	return false
