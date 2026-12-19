extends SceneTree
## Belt v2's edge flow, what is DRAWN (--belt-v2-edge-flow, task lt-v2edge): a run told late (the open record first, the
## closed one after the engine passed the run's end) must leave the drawing's history as the run told on time (the lane
## moves only on the run's ticks), not with the lane let go until the closed record came.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_edge_hist_test.gd
##
## Skips (exit 0) without the native library. Exit 1 on a failure.

const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesDrawNative") \
			or not ClassDB.class_has_method("BeltLinesNative", "sink_state"):
		print("belt_v2_edge_hist_test: SKIP (no native library with edge flow)")
		quit(0)
		return
	for cap_each in [true, false]:
		_late(cap_each, 5)
		_late(cap_each, 2)
	print("belt_v2_edge_hist_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_edge_hist_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


## One sink piece 1024 long, speed 8, four items packed standing from place 64 (a hold set before).
func _engine() -> RefCounted:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("build", PackedInt64Array([9701, 1024, 8, -1, 1, 0]),
		PackedInt64Array([9701, 64, 601, 1, 1, 9701, 128, 602, 1, 1, 9701, 192, 603, 1, 1, 9701, 256, 604, 1, 1]), 100)
	e.call("sink", 100, 9701, 2, 0, 0)
	return e


func _draw(e: RefCounted) -> RefCounted:
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_pieces", PackedInt64Array([9701, 1, 1024, 8, 0, 2560, -512, 2560, -1024, 2560]))
	d.call("set_height", 0.1)
	return d


func _place(d: RefCounted, t: float, uid: int) -> float:
	var a: PackedFloat64Array = d.call("items_at", t, PackedInt64Array())
	for i in range(0, a.size(), 7):
		if int(a[i]) == uid:
			return float(a[i + 2])
	return -1.0


func _step(e: RefCounted, d: RefCounted, to: int, cap_each: bool) -> void:
	if cap_each:
		for t in range(int(e.call("tick")) + 1, to + 1):
			e.call("step_to", t)
			d.call("capture")
	else:
		e.call("step_to", to)
		d.call("capture")


## Run: start 102 (moves 102-104 by the event at 101), 24 units. Told on time (truth) and late (open at 101, closed
## when the engine is `ahead` ticks past the run's end).
func _late(cap_each: bool, ahead: int) -> void:
	var tr := _engine()
	var td := _draw(tr)
	var e := _engine()
	var d := _draw(e)
	td.call("capture")
	d.call("capture")
	var own := 100000
	tr.call("schedule", PackedInt64Array([8, 101, 9701, 2, 24, own, 0, 0, 8, 104, 9701, 2, 0, own, 0, 0]))
	_step(tr, td, 120, true)
	e.call("schedule", PackedInt64Array([8, 101, 9701, 1, 0, own, 0, 0]))
	_step(e, d, 104 + ahead, cap_each)
	e.call("schedule", PackedInt64Array([8, 101, 9701, 2, 24, own, 0, 0, 8, 104, 9701, 2, 0, own, 0, 0]))
	_step(e, d, 120, cap_each)
	var bad := ""
	for t in range(98, 112):
		var a := _place(td, float(t), 601)
		var b := _place(d, float(t), 601)
		if absf(a - b) > 0.001:
			bad += " t%d %.0f/%.0f" % [t, b, a]
	_check(bad == "", "told late (capture each tick %s, engine %d past the run's end): drawn history as told on time (drawn/truth:%s)" % [cap_each, ahead, bad])
