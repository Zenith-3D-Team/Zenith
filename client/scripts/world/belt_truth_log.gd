extends RefCounted
## --belt-truth-log=<file> (tools/belt_truth.py, testing only): what the client draws of belt items, every frame,
## from the last layer before the GPU, against which the tool measures the game's own items.
##
## The records and lattice pages, the paths and the lattice mask that belt_items.gd uploads to the GPU are handed
## to an evaluator of its own (a second belt_mv.gd, the shader's twin, C++ BeltMvNative where the library is
## loaded) as they are uploaded; each frame it places every slot of every kind (all distance bands) on the drawn
## clock the shaders get that frame, as belt_path.gdshaderinc would. A line a frame:
##   {"f": frame, "ms": msec, "t": drawn tick (absolute), "c": clock as the shaders get it, "st": the frame's game ticks, "vr": [x0, z0, x1, z1]
##    the shaders' item view rect, "k": [[item name, path (0 records, 1 lattice), kind shown (0 its model still
##    loading), [x, z, ...] in 1/256 tile], ...]}
## Only slots the shader shows (not hidden, not masked, not handed over, not under the ground) inside the
## --belt-truth-rect rectangles (Factorio x0,y0,x1,y1;... with a 1-tile margin; none = everything) are written.
## Each job applied also writes the simulation's rewrites of lane item lists (BeltSimNative.take_rewrites):
##   {"rw": [tick, key, cause, result, n before, n after, (uid, place) before..., (uid, place) after..., ...]}
## and the frame it was applied in.
##
## --belt-truth-cmd=<file>: a file the tool appends commands to, read every few frames:
##   shot	<png>            the window as it is now
##   burst	<dir>	<n>        the next n frames, one png each
##   switch	<name>=<value>   a live switch, as the debug menu sets it (BeltTruthLog.switch_hook)
##   log	on|off             frames written or not (with a command file the log starts off; rewrites too)
##   rects	<x0,y0,x1,y1;...>  the rectangles written from now on
##   ready                    a line saying whether the view has loaded (BeltTruthLog.ready_hook; the tool's wait)
##   zdrop	<item>	<x>	<y>      a Z drop of the item at that place (Factorio tiles) through the client's own Z
##                            path (BeltTruthLog.drop_hook: player_input.gd _truth_drop; tools/belt_truth.py's zdrop-loop)
##   at	<tick>	<command...>     one of the above on the first frame drawn at or past that game tick (a fixture's
##                            replay, tools/belt_truth.py --fixture: toggles and screenshots on the same ticks each run)

const BeltMv := preload("res://scripts/world/belt_mv.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")

const STRIDE := 16
const CMD_EVERY := 6  # frames between reads of the command file

## Set by whoever can turn a live switch by name (debug menu): (name: String, value: String) -> String (what it did).
static var switch_hook := Callable()
## `ready`: a line {"ready": {...}, "f": frame} from belt_items.gd's _truth_ready (the tool's world-loaded wait).
static var ready_hook := Callable()
## `zdrop`: (item: String, x: float, y: float) -> String, player_input.gd's _truth_drop (the key's Z path).
static var drop_hook := Callable()

var mv: BeltMv
var _f: FileAccess
var _rects: Array[Rect2] = []
var _rec := {}  # kind key -> instances drawn (the MultiMesh's visible count: slots past it are stale)
var _lat := {}
var _frame := 0
var _cmd_path := ""
var _cmd_pos := 0
var _burst_dir := ""
var _burst_left := 0
var _burst_no := 0
var _names := {}  # kind key -> item name
var _on := true
var _due: Array = []  # [[tick, words]] (at), by tick
## (belt_items.gd) When its _process started this frame.
var process_start_usec := 0
## The frame's game time in ticks as the drawn clock was given it (delta x the clock's rate; a replay's recorded delta): "st".
var frame_step := 0.0
var _rect_floats := PackedFloat32Array()  # (the rectangles for BeltMvNative.drawn_points)
## The C++ evaluator's own filter (a GDScript loop over every instance cost a 1600x900 window most of its frames).
var _native_points := false
## --belt-truth-log-items=off (tools/belt_truth.py --client-log frames): each frame's number, wall time and drawn tick
## only, no items (what the item log itself costs a frame, measured by leaving it out).
var items_on := true
## --belt-truth-shots-async=off: screenshots saved on the main thread, as before.
var shots_async := true


func _set_rects(rects: String) -> void:
	_rect_floats = PackedFloat32Array()
	_rects.clear()
	for part in rects.split(";", false):
		var v := part.split_floats(",")
		if v.size() == 4:
			_rects.append(Rect2(minf(v[0], v[2]) - 1.0, minf(v[1], v[3]) - 1.0, absf(v[2] - v[0]) + 2.0, absf(v[3] - v[1]) + 2.0))
	for r in _rects:
		_rect_floats.append_array(PackedFloat32Array([r.position.x, r.position.y, r.end.x, r.end.y]))


func _init(path: String, rects: String, cmd: String) -> void:
	mv = BeltMv.new()
	mv.band_cap = 2
	_native_points = mv.has_native() and mv._native.has_method(&"drawn_points")
	_f = FileAccess.open(path, FileAccess.WRITE)
	_cmd_path = cmd
	_on = cmd == ""
	_set_rects(rects)
	if _f != null:
		_f.store_line(JSON.stringify({"hello": 1, "native": mv.has_native(), "rects": rects}))


static func from_args(args: PackedStringArray) -> RefCounted:
	var path := ""
	var rects := ""
	var cmd := ""
	for a in args:
		if a.begins_with("--belt-truth-log="):
			path = a.substr(17)
		elif a.begins_with("--belt-truth-rect="):
			rects = a.substr(18)
		elif a.begins_with("--belt-truth-cmd="):
			cmd = a.substr(17)
	if path == "":
		return null
	var log: RefCounted = new(path, rects, cmd)
	log.set("items_on", not args.has("--belt-truth-log-items=off"))
	log.set("shots_async", not args.has("--belt-truth-shots-async=off"))
	return log


# --- the uploads, as belt_items.gd makes them --------------------------------------------------------

func rec_pages(p: Dictionary) -> void:
	mv.update_rec_pages(p)


func lat_pages(p: Dictionary) -> void:
	mv.update_lat_pages(p)


func paths(img: Image) -> void:
	mv.update_paths(img)


func mask(tiles: Array, on: bool) -> void:
	mv.update_mask(tiles, on)


func mask_on(on: bool) -> void:
	mv.set_mask_on(on)


func rec_kind(key: int, base: int, n: int, cap: int) -> void:
	_rec[key] = n
	mv.set_rec_kind(key, base, n, cap)


func lat_kind(key: int, base: int, n: int, cap: int) -> void:
	_lat[key] = n * 2  # (two instances a slot: the slot and its pre-roll copy, belt_mv.gd)
	mv.set_lat_kind(key, base, n, cap)


func reset() -> void:
	mv.reset()
	_rec.clear()
	_lat.clear()
	if _f != null:
		_f.store_line(JSON.stringify({"reset": _frame}))


## A job applied: the simulation's lane rewrites since the last (native simulation only).
func applied(sim: Object, tick: float) -> void:
	if _f == null or sim == null or not sim.has_method(&"take_rewrites"):
		return
	if not bool(sim.call("get_rewrite_log_on")):
		sim.call("set_rewrite_log_on", true)
		return
	var rw: PackedInt64Array = sim.call("take_rewrites")
	if rw.size() > 0 and _on:
		_f.store_line(JSON.stringify({"rw": Array(rw), "f": _frame, "t": tick}))


# --- every frame ---------------------------------------------------------------------------------------

func frame(drawn: float, clock: float, vrect: Vector4, aabb: AABB, cards: Node, lat_cards: Node) -> void:
	_frame += 1
	if _f == null:
		return
	if _cmd_path != "" and _frame % CMD_EVERY == 0:
		_read_cmds()
	while not _due.is_empty() and drawn >= float(_due[0][0]):
		var due_words: PackedStringArray = _due.pop_front()[1]
		_run_cmd(due_words)
	if not _on:
		return
	if not items_on:
		# (--belt-truth-log-items=off) Frame times only: the harness's own cost measured without the item log.
		_f.store_line(JSON.stringify({"f": _frame, "ms": Time.get_ticks_msec(), "us_t": Time.get_ticks_usec(), "t": drawn, "c": clock, "st": frame_step, "k": []}))
		return
	var t0 := Time.get_ticks_usec()
	mv.step(clock, vrect, null, null, aabb, true)
	var t1 := Time.get_ticks_usec()
	var kinds: Array = []
	for pass_lat in [false, true]:
		var keys: Dictionary = _lat if pass_lat else _rec
		var target: Node = lat_cards if pass_lat else cards
		for key: int in keys:
			if _native_points:
				var npts: PackedInt32Array = mv._native.call("drawn_points", pass_lat, key, int(keys[key]), _rect_floats)
				if not npts.is_empty():
					kinds.append([_name(key, target), 1 if pass_lat else 0, 1 if _shown(target, key) else 0, Array(npts)])
				continue
			var buf: PackedFloat32Array = mv.get_buf(pass_lat, key)
			var n := mini(buf.size() / STRIDE, int(keys[key]))
			if n == 0:
				continue
			var pts := PackedInt32Array()
			for i in n:
				var o := i * STRIDE
				if buf[o + 15] > 0.0:
					continue  # (hidden: HIDE_CLOCK; a lattice slot's pre-roll copy)
				if buf[o + 12] >= 127.5:
					continue  # (a pile's copy: its item is the record it copies, written once)
				var x := buf[o + 3]
				var z := buf[o + 11]
				if x == 0.0 and z == 0.0 and buf[o + 7] == 0.0:
					continue  # (an empty slot)
				if not _inside(x, z):
					continue
				pts.append(roundi(x * 256.0))
				pts.append(roundi(z * 256.0))
			if pts.is_empty():
				continue
			kinds.append([_name(key, target), 1 if pass_lat else 0, 1 if _shown(target, key) else 0, Array(pts)])
	# "us": [this frame's belt_items._process before the log, the evaluation, the collection] in microseconds
	# (the log's own cost, so a slow frame can be told from one the log made slow).
	_f.store_line(JSON.stringify({"f": _frame, "ms": Time.get_ticks_msec(), "t": drawn, "c": clock,
		"vr": [vrect.x, vrect.y, vrect.z, vrect.w], "us": [t0 - process_start_usec, t1 - t0, Time.get_ticks_usec() - t1],
		"fps": Engine.get_frames_per_second(), "st": frame_step, "k": kinds}))
	if _burst_left > 0:
		_burst_left -= 1
		_burst_no += 1
		_shot(_burst_dir.path_join("burst_%04d_f%d.png" % [_burst_no, _frame]))


func _inside(x: float, z: float) -> bool:
	if _rects.is_empty():
		return true
	for r in _rects:
		if x >= r.position.x and x <= r.end.x and z >= r.position.y and z <= r.end.y:
			return true
	return false


func _name(key: int, target: Node) -> String:
	if _names.has(key):
		return _names[key]
	var nm := str(ItemCards.item_of(key))
	if target != null and "protos" in target and target.protos != null:
		var s: String = target.protos.item_name(ItemCards.item_of(key))
		if s != "":
			nm = s
			_names[key] = nm
	return nm


## Whether the kind's MultiMesh is shown (a kind whose model is still being read is hidden: item_cards.gd _kind).
func _shown(target: Node, key: int) -> bool:
	if target == null or not ("_kinds" in target):
		return true
	var mmi = target._kinds.get(key)
	return mmi == null or (mmi as Node3D).visible


func _shot(path: String) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var img := tree.root.get_texture().get_image()
	if img != null:
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		if shots_async:
			# (the PNG written on a worker: on the main thread a 1280x720 shot was a 120 ms frame every 4 s, which
			# the run then measured as the client's own stutter; --belt-truth-shots-async=off = before)
			var save_png := func() -> void: img.save_png(path)
			WorkerThreadPool.add_task(save_png, false, "belt truth shot")
		else:
			img.save_png(path)
		if _f != null:
			_f.store_line(JSON.stringify({"shot": path, "f": _frame}))


func _read_cmds() -> void:
	var cf := FileAccess.open(_cmd_path, FileAccess.READ)
	if cf == null:
		return
	if cf.get_length() <= _cmd_pos:
		return
	cf.seek(_cmd_pos)
	var text := cf.get_buffer(cf.get_length() - _cmd_pos).get_string_from_utf8()
	var last_nl := text.rfind("\n")
	if last_nl < 0:
		return
	_cmd_pos += text.substr(0, last_nl + 1).to_utf8_buffer().size()
	for line in text.substr(0, last_nl).split("\n", false):
		var w := line.strip_edges().split("	", false)
		if w.is_empty():
			continue
		if w[0] == "at" and w.size() >= 3:
			var at_tick := float(w[1])
			var i := _due.size()
			while i > 0 and float(_due[i - 1][0]) > at_tick:
				i -= 1
			_due.insert(i, [at_tick, w.slice(2)])
			continue
		_run_cmd(w)
	if _f != null:
		_f.flush()


func _run_cmd(w: PackedStringArray) -> void:
	if w[0] == "shot" and w.size() >= 2:
		_shot(w[1])
	elif w[0] == "burst" and w.size() >= 3:
		_burst_dir = w[1]
		_burst_left = int(w[2])
	elif w[0] == "log" and w.size() >= 2:
		_on = w[1] == "on"
		if _f != null:
			_f.store_line(JSON.stringify({"log": w[1], "f": _frame}))
	elif w[0] == "rects" and w.size() >= 2:
		_set_rects(w[1])
	elif w[0] == "ready":
		if _f != null:
			_f.store_line(JSON.stringify({"ready": ready_hook.call() if ready_hook.is_valid() else {}, "f": _frame}))
	elif w[0] == "zdrop" and w.size() >= 4:
		var said := "no drop hook"
		if drop_hook.is_valid():
			said = str(drop_hook.call(w[1], float(w[2]), float(w[3])))
		if _f != null:
			_f.store_line(JSON.stringify({"zdrop": [w[1], float(w[2]), float(w[3])], "did": said, "f": _frame}))
	elif w[0] == "switch" and w.size() >= 2:
		var name := w[1].get_slice("=", 0)
		var value := w[1].get_slice("=", 1)
		var did := "no switch hook"
		if switch_hook.is_valid():
			did = str(switch_hook.call(name, value))
		if _f != null:
			_f.store_line(JSON.stringify({"switch": w[1], "did": did, "f": _frame}))


func close() -> void:
	if _f != null:
		_f.flush()
		_f = null
