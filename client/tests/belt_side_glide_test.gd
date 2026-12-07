extends SceneTree
## --belt-side-glide (belt-tjunction, owner: "the animation is a teleport"; side-slide2, owner: "instead of the
## cartoony quick jump forward, have them slide nicely into place"): an item the simulation puts through a side-load
## slides from the side belt's end onto its lane instead of jumping there. A T junction fed to BeltItems as `bs`
## messages (C++ draw only: the GDScript draw is frozen), one item coming up either lane of the side belt; its drawn
## place frame by frame: on (the smooth slide) about belt speed with no dart or kink, ending on the simulated place;
## quick (the first glide) no jump but a dart; off: the jump.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_side_glide_test.gd   (exit 1 on failure)

const BeltItems := preload("res://scripts/world/belt_items.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const UID := 1101

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## lm's 12 integers: exit (ex, ey) and entry (en_x, en_y) in tiles.
func _lane(key: int, ex: float, ey: float, en_x: float, en_y: float) -> Array:
	return [key, 1, 256, 8, roundi(ex * 256.0), roundi(ey * 256.0), roundi((ex + en_x) * 128.0), roundi((ey + en_y) * 128.0),
		roundi(en_x * 256.0), roundi(en_y * 256.0), 0, 0]


func _feed(items: Node3D, k: int, extra: Dictionary) -> void:
	var m := {"t": "bs", "k": k, "p": 6, "w": 100, "fx": 2 * 256, "fy": 11 * 256, "fr": 40}
	m.merge(extra, true)
	items.handle(m)
	items._process(1.0 / 60.0)


## Through the hand-over of one side-loaded item (side lane `line`: 2 the upstream, east one, 1 the downstream):
## [largest drawn move between two frames (tiles, on the ground), where it ended, largest change of that move from
## one frame to the next (a kink or a dart), the frame the hand-over began, where the off run has it each frame].
func _run(mode: String, line: int, length := 3.0) -> Array:
	BeltItems.side_glide = mode != "off"
	BeltItems.side_glide_quick = mode == "quick"
	BeltItems.side_glide_len = length
	BeltItems.State.draw_native = true
	var items := BeltItems.new()
	root.add_child(items)
	items._sync = true
	items.watch_all = true
	# Main belt: units 1..4 going west on row y 10 (line 1 the south lane, y 10.75; line 2 y 10.25). Side belt:
	# units 11, 12 going north on column x 2 (line 1 x 2.25, line 2 x 2.75), side-loading onto unit 3.
	var lm: Array = []
	for u in [1, 2, 3, 4]:
		for ln in [1, 2]:
			lm.append_array(_lane(u * 8 + ln, u - 1.0, 10.75 if ln == 1 else 10.25, float(u), 10.75 if ln == 1 else 10.25))
	for k in 2:
		var u: int = 11 + k
		for ln in [1, 2]:
			var x := 2.25 if ln == 1 else 2.75
			lm.append_array(_lane(u * 8 + ln, x, 11.0 + k, x, 12.0 + k))
	var k0 := 1000
	var sl: Array = [12 * 8 + line, k0, 1, UID, 1, 128, 1]
	_feed(items, k0, {"lm": lm, "sl": sl})
	var prev: Variant = null
	var prev_d := Vector2()
	var biggest := 0.0
	var kink := 0.0
	var began := -1
	var at := Vector3()
	var trace: Array = []
	for t in range(1, 120):
		_feed(items, k0 + t, {})
		var p: Variant = items.position_of(UID)
		trace.append(p)
		if p == null:
			continue
		var q: Vector3 = p
		if prev != null:
			var dv := Vector2(q.x - (prev as Vector3).x, q.z - (prev as Vector3).z)
			var d := dv.length()
			biggest = maxf(biggest, d)
			# (From the frame after the hand-over began: before it the item's record stands at the side belt's end
			# until the side-load's change comes, a frame here, as before this change.)
			if began >= 0:
				kink = maxf(kink, (dv - prev_d).length())
			if began < 0 and q.z < 10.999:
				began = t
			if OS.has_environment("TJ_DEBUG") and (d > 0.05 or (dv - prev_d).length() > 0.01 or (mode == "on" and t >= 50 and t <= 84)):
				print("  %s line %d t%d move %.3f change %.3f at %s" % [mode, line, t, d, (dv - prev_d).length(), q])
			prev_d = dv
		prev = q
		at = q
	items.queue_free()
	return [biggest, at, kink, began, trace]


func _initialize() -> void:
	NativeLibrary.ensure()
	if not ClassDB.class_exists("BeltDrawNative"):
		print("belt_side_glide_test: no BeltDrawNative loaded: skipped")
		quit(0)
		return
	# (A yellow belt moves 8/256 = 0.031 tiles a tick; the hand-over is 0.25 tiles across and on along the lane.)
	const STEP := 8.0 / 256.0
	for line in [2, 1]:
		var on := _run("on", line)
		var quick := _run("quick", line)
		var off := _run("off", line)
		print("line %d: slide on: largest move a frame %.3f tiles (%.2fx belt), largest change %.4f, ended at %s; quick: %.3f (%.2fx), change %.4f; off: %.3f, ended at %s" % [
			line, on[0], on[0] / STEP, on[2], on[1], quick[0], quick[0] / STEP, quick[2], off[0], off[1]])
		check(off[0] > 0.15, "line %d: glide off: the hand-over jumps (%.3f tiles in a frame), as before" % [line, off[0]])
		check(quick[0] < 0.09, "line %d: quick glide: no jump (%.3f tiles in a frame)" % [line, quick[0]])
		# The smooth slide: about belt speed (a third over at most), no dart or kink (its move changes less than
		# a third of a belt step from frame to frame), the same end as the jump's, and on the sim's place once over.
		check(on[0] < STEP * 1.35, "line %d: slide on: at about belt speed (largest move %.3f tiles, %.2fx belt)" % [line, on[0], on[0] / STEP])
		check(on[2] < STEP * 0.34, "line %d: slide on: no dart or kink (move changed by %.4f tiles between frames)" % [line, on[2]])
		check((on[1] as Vector3).distance_to(off[1]) < 0.02, "line %d: slide on and off end in the same place (%s vs %s)" % [line, on[1], off[1]])
		check((on[1] as Vector3).z < 11.0, "line %d: the item ended on the main belt (z %.2f)" % [line, (on[1] as Vector3).z])
		var tr_on: Array = on[4]
		var tr_off: Array = off[4]
		var after := -1
		for i in range(tr_on.size() - 1, -1, -1):
			if tr_on[i] == null or tr_off[i] == null or (tr_on[i] as Vector3).distance_to(tr_off[i]) > 0.004:
				after = i + 1
				break
		check(after >= 0 and after < tr_on.size() - 10, "line %d: slide on: back on the simulated place and staying there (from frame %d of %d)" % [line, after + 1, tr_on.size()])
		if line == 2:
			var longer := _run("on", line, 5.0)
			check(longer[0] < on[0], "--belt-side-glide-len=5: gentler (%.3f vs %.3f tiles a frame)" % [longer[0], on[0]])
	print("belt_side_glide_test: FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
