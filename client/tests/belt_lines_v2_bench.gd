extends SceneTree
## Step cost of BeltLinesNative (the Lines engine, v2) on a bus-sized set of lines, headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_lines_v2_bench.gd -- [--lines=2000]
##
## 2,000 lines of 32 belt pieces (32 tiles each), four tiers mixed; 80% packed (64 apart,
## nine tenths full), 20% sparse (100-300 apart). Flowing: every line a closed ring (runs for ever). Standing: every
## line ends nowhere, its items queued at the end. Prints microseconds a tick (the engine's own clock, no GDScript
## between ticks) with and without the rewind window's log, standing with and without sleeping lines, and a 16-tick
## rewind and replay. Numbers only; nothing asserted.

const NativeLibrary := preload("res://scripts/native_library.gd")
const PIECES := 32


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_lines_v2_bench: SKIP (no native library)")
		quit(0)
		return
	var n := 2000
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--lines="):
			n = int(a.get_slice("=", 1))
	var flowing := _world(n, true)
	var standing := _world(n, false)
	print("belt_lines_v2_bench: %d lines, %d items (flowing), %d items (standing)" % [n, flowing[2], standing[2]])
	for w in [32, 0]:
		var e := _engine(flowing, w, true)
		e.step_timed(120)  # settle
		var us: float = e.step_timed(600)
		var st: Dictionary = e.stats()
		print("  flowing rings, window %2d: %8.1f us a tick (%d blocks, %d hand-overs in all)" % [w, us / 600.0, int(st["blocks"]), int(st["handovers"])])
		if w > 0:
			var t0 := Time.get_ticks_usec()
			for k in 20:
				e.rewind(16)
				e.step_timed(16)
			print("  rewind 16 + step 16 again:  %8.1f us (whole set)" % [float(Time.get_ticks_usec() - t0) / 20.0])
	for sleep in [true, false]:
		var e := _engine(standing, 32, sleep)
		e.step_timed(600)  # (every line runs into its end and stands)
		var us: float = e.step_timed(600)
		print("  standing, sleep %-5s:       %8.1f us a tick" % [str(sleep), us / 600.0])
	quit(0)


## [pieces, items, item count]
func _world(n: int, ring: bool) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = 2026
	var pieces := PackedInt64Array()
	var items := PackedInt64Array()
	var count := 0
	var uid := 1
	for li in n:
		var speed: int = [8, 16, 24, 32][li % 4]
		var base := li * 100
		for p in PIECES:
			# piece base+p runs into base+p-1; the front piece (p = 0) into the back one for a ring
			var nxt := base + p - 1 if p > 0 else (base + PIECES - 1 if ring else -1)
			pieces.append_array([base + p, 256, speed, nxt, 0, 0])
		var length := PIECES * 256
		var packed := li % 5 != 0
		var d := 0 if not ring else rng.randi_range(0, 63)
		var stop := length * 9 / 10 if packed else length
		while d < stop:
			items.append_array([base + d / 256, d % 256, uid, 1 + li % 3, 1])
			uid += 1
			count += 1
			d += 64 if packed else rng.randi_range(100, 300)
	return [pieces, items, count]


func _engine(world: Array, window: int, sleep: bool) -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.set_window(window)
	e.set_sleep(sleep)
	e.build(world[0], world[1], 0)
	return e
