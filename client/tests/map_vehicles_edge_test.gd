extends SceneTree
## Q2/Q3 coverage borders and the map's vehicles, headless:
## - CursorOverlay.outline_rects: the union of squares' border, strips inside it, kept only where the
##   ground just outside is in no square (overlaps, shared edges, the same square twice, inner corners);
## - RoboportLinks.coverage_marks adds the construction and logistic unions' borders (`--roboport-coverage-edge`,
##   off = the two tints alone);
## - UiModel keeps `mtr`'s `lp` (one prototype id per carriage) and `v` (other vehicles);
## - MapLayers (`--map-vehicles`) draws carriages by their minimap picture (or their colour without an
##   install), cars and tanks as Factorio's chart vehicle box, and finds each row again through
##   batch_trains's colour slot past 255 rows.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/map_vehicles_edge_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var CursorOverlay: Script
var GroundHeight: Script
var RoboportLinks: Script
var Switches: Script
var MapLayers: Script
var UiModel: Script

var _checks := 0
var _fails := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("map-vehicles-edge-test")
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure():
		print("FAIL: native library missing")
		quit(1)
		return
	CursorOverlay = load("res://scripts/player/cursor_overlay.gd")
	GroundHeight = load("res://scripts/world/ground_height.gd")
	RoboportLinks = load("res://scripts/world/roboport_links.gd")
	Switches = load("res://scripts/switches.gd")
	MapLayers = load("res://scripts/ui/factorio/map_layers.gd")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	_test_outline()
	_test_coverage_marks()
	await _test_roboport_hover_scale()
	await _test_map_vehicles()
	TestEnv.clean()
	print("map_vehicles_edge_test: %d checks, %d failures" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


static func _in_any(rects: Array, p: Vector2) -> bool:
	for r: Rect2 in rects:
		if r.has_point(p):
			return true
	return false


static func _area(rects: Array) -> float:
	var a := 0.0
	for r: Rect2 in rects:
		a += r.get_area()
	return a


static func _has_overlap(rects: Array) -> bool:
	for i in rects.size():
		for j in range(i + 1, rects.size()):
			if (rects[i] as Rect2).intersects(rects[j]):
				return true
	return false


func _test_outline() -> void:
	var w := 0.2
	# One square: its frame.
	var one: Array = CursorOverlay.outline_rects([Rect2(0, 0, 10, 10)], w)
	_check(is_equal_approx(_area(one), 10.0 * 10.0 - 9.6 * 9.6), "one square's border is its frame: %s" % [_area(one)])
	# The same square twice: still one frame, not cut away by itself.
	var twice: Array = CursorOverlay.outline_rects([Rect2(0, 0, 10, 10), Rect2(0, 0, 10, 10)], w)
	_check(is_equal_approx(_area(twice), _area(one)), "the same square twice draws one frame")
	# Two overlapping squares (the second up and right): the union's border only.
	var a := Rect2(0, 0, 10, 10)
	var b := Rect2(6, -4, 10, 10)
	var both: Array = CursorOverlay.outline_rects([a, b], w)
	_check(_in_any(both, Vector2(3, 0.1)) and _in_any(both, Vector2(12, -3.9)) and _in_any(both, Vector2(15.9, 3))
		and _in_any(both, Vector2(3, 9.9)) and _in_any(both, Vector2(0.1, 5)),
		"the union's outer edges are drawn")
	_check(not _in_any(both, Vector2(8, 0.1)) and not _in_any(both, Vector2(6.1, 2)) and not _in_any(both, Vector2(9.9, 3))
		and not _in_any(both, Vector2(8, 5.9)) and _in_any(both, Vector2(12, 5.9)),
		"edges inside the other square are not drawn")
	_check(_in_any(both, Vector2(6.1, 0.1)) and _in_any(both, Vector2(10 - 0.1, 6 - 0.1)),
		"inner corners are filled where the two borders meet")
	_check(not _has_overlap(both), "the border's strips don't overlap (no doubled tint)")
	# Shared top edge (side by side, same row): one straight top line, none between them.
	var row: Array = CursorOverlay.outline_rects([Rect2(0, 0, 10, 10), Rect2(5, 0, 10, 10)], w)
	_check(_in_any(row, Vector2(7, 0.1)) and _in_any(row, Vector2(7, 9.9)) and not _in_any(row, Vector2(10 - 0.1, 5))
		and not _in_any(row, Vector2(5.1, 5)), "squares in a row: shared top and bottom lines, no line between them")
	# A square wholly inside another: only the outer one's frame.
	var inner: Array = CursorOverlay.outline_rects([Rect2(0, 0, 20, 20), Rect2(5, 5, 4, 4)], w)
	_check(not _in_any(inner, Vector2(5.1, 7)) and is_equal_approx(_area(inner), 20.0 * 20.0 - 19.6 * 19.6),
		"a square inside another adds no border")
	# 3-roboport T-junction (two touching squares along a third square's bottom edge): zero interior seam stubs.
	for bw: float in [0.2, 0.35]:
		var t_rects := [Rect2(0, 0, 50, 50), Rect2(-25, 50, 50, 50), Rect2(25, 50, 50, 50)]
		var t_out: Array = CursorOverlay.outline_rects(t_rects, bw)
		var t_expect := 7500.0 - ((50.0 - 2.0 * bw) * 50.0 + (100.0 - 2.0 * bw) * (50.0 - 2.0 * bw))
		var t_clean := not _in_any(t_out, Vector2(25, 50.0 - bw * 0.5)) and not _in_any(t_out, Vector2(25, 50.0 + bw * 0.5)) \
			and not _in_any(t_out, Vector2(10, 50.0 - bw * 0.5)) and not _in_any(t_out, Vector2(40, 50.0 - bw * 0.5)) \
			and not _in_any(t_out, Vector2(25, 75))
		var t_outer := _in_any(t_out, Vector2(bw * 0.5, 25)) and _in_any(t_out, Vector2(50.0 - bw * 0.5, 25)) \
			and _in_any(t_out, Vector2(25, bw * 0.5)) and _in_any(t_out, Vector2(-25.0 + bw * 0.5, 75)) \
			and _in_any(t_out, Vector2(75.0 - bw * 0.5, 75)) and _in_any(t_out, Vector2(25, 100.0 - bw * 0.5)) \
			and _in_any(t_out, Vector2(bw * 0.5, 50.0 + bw * 0.5)) and _in_any(t_out, Vector2(50.0 - bw * 0.5, 50.0 + bw * 0.5))
		_check(t_clean and t_outer and not _has_overlap(t_out) and is_equal_approx(_area(t_out), t_expect),
			"3-roboport T-junction (w=%.2f): zero interior seam stubs, clean outer perimeter & inner corners (area=%.2f vs %.2f)"
			% [bw, _area(t_out), t_expect])
		var flush_t: Array = CursorOverlay.outline_rects([Rect2(0, 0, 100, 50), Rect2(0, 50, 50, 50), Rect2(50, 50, 50, 50)], bw)
		var flush_expect := 10000.0 - (100.0 - 2.0 * bw) * (100.0 - 2.0 * bw)
		_check(not _in_any(flush_t, Vector2(50, 50.0 - bw * 0.5)) and not _in_any(flush_t, Vector2(50, 75))
			and not _has_overlap(flush_t) and is_equal_approx(_area(flush_t), flush_expect),
			"flush T-junction (w=%.2f): zero 2*bw x bw stub at seam (area=%.2f vs %.2f)" % [bw, _area(flush_t), flush_expect])
		# 2x2 roboport grid (both touching edge-to-edge and overlapping): clean outer frame, zero interior cross stubs.
		var grid_touch: Array = CursorOverlay.outline_rects([
			Rect2(0, 0, 50, 50), Rect2(50, 0, 50, 50), Rect2(0, 50, 50, 50), Rect2(50, 50, 50, 50)
		], bw)
		var grid_clean := not _in_any(grid_touch, Vector2(50, 50)) and not _in_any(grid_touch, Vector2(50, 25)) \
			and not _in_any(grid_touch, Vector2(25, 50)) and not _in_any(grid_touch, Vector2(50, 75)) \
			and not _in_any(grid_touch, Vector2(75, 50))
		_check(grid_clean and _in_any(grid_touch, Vector2(bw * 0.5, 50)) and _in_any(grid_touch, Vector2(100.0 - bw * 0.5, 50))
			and not _has_overlap(grid_touch) and is_equal_approx(_area(grid_touch), flush_expect),
			"2x2 touching roboport grid (w=%.2f): clean outer perimeter, zero interior cross stubs" % bw)
		var grid_overlap: Array = CursorOverlay.outline_rects([
			Rect2(0, 0, 50, 50), Rect2(48, 0, 50, 50), Rect2(0, 48, 50, 50), Rect2(48, 48, 50, 50)
		], bw)
		var ov_expect := 98.0 * 98.0 - (98.0 - 2.0 * bw) * (98.0 - 2.0 * bw)
		_check(not _in_any(grid_overlap, Vector2(49, 49)) and not _has_overlap(grid_overlap)
			and is_equal_approx(_area(grid_overlap), ov_expect),
			"2x2 overlapping roboport grid (w=%.2f): clean outer perimeter, zero interior stubs" % bw)


func _test_coverage_marks() -> void:
	var links = RoboportLinks.new(null)
	var ports := [[Vector2(0, 0), 25.0, 55.0, 1], [Vector2(40, 0), 25.0, 55.0, 2]]
	var was_edge: bool = RoboportLinks.coverage_edge
	var was_thin: bool = RoboportLinks.coverage_edge_thin
	RoboportLinks.coverage_edge = true
	RoboportLinks.coverage_edge_thin = false
	var marks: Array = links.coverage_marks(ports)
	var colours := marks.map(func(m: Dictionary) -> Color: return m["c"])
	_check(marks.size() == 4 and colours.has(CursorOverlay.CONSTRUCTION_EDGE) and colours.has(CursorOverlay.LOGISTIC_EDGE),
		"coverage_marks: both tints and both unions' borders: %s" % [colours])
	var log_edge: Array = []
	var edge_flags: Array = []
	for m: Dictionary in marks:
		if m["c"] == CursorOverlay.LOGISTIC_EDGE:
			log_edge = m["rects"]
			edge_flags.append(bool(m.get("edge", false)))
		elif m["c"] == CursorOverlay.CONSTRUCTION_EDGE:
			edge_flags.append(bool(m.get("edge", false)))
	_check(_in_any(log_edge, Vector2(-24.9, 0)) and _in_any(log_edge, Vector2(64.9, 0)) and not _in_any(log_edge, Vector2(24.9, 0))
		and not _in_any(log_edge, Vector2(15.1, 0)) and edge_flags == [true, true],
		"the logistic border runs round the union, not between the two roboports, and marks raised edge layer")
	# 3-roboport T-junction via coverage_marks: zero interior border stubs + raised overlay mesh check.
	var t_ports := [
		[Vector2(25, 25), 25.0, 55.0, 1],
		[Vector2(0, 75), 25.0, 55.0, 2],
		[Vector2(50, 75), 25.0, 55.0, 3],
	]
	var t_marks: Array = links.coverage_marks(t_ports)
	var t_log_edge: Array = []
	for m: Dictionary in t_marks:
		if m["c"] == CursorOverlay.LOGISTIC_EDGE:
			t_log_edge = m["rects"]
	_check(not _in_any(t_log_edge, Vector2(25, 49.9)) and not _in_any(t_log_edge, Vector2(25, 50.1))
		and not _in_any(t_log_edge, Vector2(25, 75)) and _in_any(t_log_edge, Vector2(25, 0.2)),
		"3-roboport T-junction coverage_marks: zero interior logistic border stubs, outer perimeter present")
	var overlay = CursorOverlay.new()
	root.add_child(overlay)
	overlay.show_marks(t_marks)
	var fill_verts: PackedVector3Array = overlay._areas.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var edge_verts: PackedVector3Array = overlay._area_edges.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var edge_mat := overlay._area_edges.material_override as ShaderMaterial
	_check(overlay._areas.visible and overlay._area_edges.visible
		and is_equal_approx(fill_verts[0].y, CursorOverlay.AREA_LIFT)
		and is_equal_approx(edge_verts[0].y, CursorOverlay.AREA_EDGE_LIFT)
		and edge_mat != null and edge_mat.render_priority == GroundHeight.AREA_EDGE_PRIORITY,
		"default coverage edge draws raised above fills (y=%.3f vs %.3f, prio=%d)"
		% [edge_verts[0].y, fill_verts[0].y, edge_mat.render_priority if edge_mat != null else 0])
	# --roboport-coverage-edge=thin and =own restore the 0.2-tile border on the fill plane.
	for flag_val: String in ["thin", "own"]:
		Switches.set_test_args(PackedStringArray(["--roboport-coverage-edge=" + flag_val]))
		RoboportLinks.refresh_switches()
		var thin_marks: Array = links.coverage_marks(t_ports)
		var thin_log: Array = []
		var any_edge_flag := false
		for m: Dictionary in thin_marks:
			if m["c"] == CursorOverlay.LOGISTIC_EDGE:
				thin_log = m["rects"]
			if bool(m.get("edge", false)):
				any_edge_flag = true
		overlay.show_marks(thin_marks)
		_check(RoboportLinks.coverage_edge and RoboportLinks.coverage_edge_thin and not any_edge_flag
			and not overlay._area_edges.visible and overlay._areas.visible
			and _in_any(thin_log, Vector2(25, 0.1)) and not _in_any(thin_log, Vector2(25, 0.25))
			and not _in_any(thin_log, Vector2(25, 49.9)),
			"--roboport-coverage-edge=%s: 0.2-tile border on fill plane, still free of T-junction stubs" % flag_val)
	Switches.set_test_args(PackedStringArray(["--roboport-coverage-edge=off"]))
	RoboportLinks.refresh_switches()
	var plain: Array = links.coverage_marks(ports)
	_check(not RoboportLinks.coverage_edge and plain.size() == 2, "--roboport-coverage-edge=off: the two tints alone, as before")
	Switches.reset_cache()
	RoboportLinks.coverage_edge = was_edge
	RoboportLinks.coverage_edge_thin = was_thin
	overlay.queue_free()


func _test_roboport_hover_scale() -> void:
	var WorldMirror: Script = load("res://scripts/world/world.gd")
	var ChunkView: Script = load("res://scripts/world/chunk_view.gd")
	var w = WorldMirror.new()
	root.add_child(w)
	w.protos.add_entities([
		[40, "roboport", "roboport", -2.0, -2.0, 2.0, 2.0, 120, 120, 120, 4, 4],
		[41, "wooden-chest", "container", -0.5, -0.5, 0.5, 0.5, 110, 100, 90, 1, 1],
	])
	for iy in 16:
		for ix in 16:
			var px := ix * 40 + 20
			var py := iy * 40 + 20
			var c := Vector2i(floori(px / 32.0), floori(py / 32.0))
			if not w.chunks.has(c):
				w.chunks[c] = ChunkView.new()
			var u := 1001 + iy * 16 + ix
			w._add([u, 40, px * 256, py * 256, 0])
	var links = RoboportLinks.new(w)
	links.radius_of = func(_id: int) -> float: return 25.0
	links.construction_radius_of = func(_id: int) -> float: return 55.0
	var v_before: int = links.version
	if not w.chunks.has(Vector2i.ZERO):
		w.chunks[Vector2i.ZERO] = ChunkView.new()
	w._add([9901, 41, 10 * 256, 10 * 256, 0])
	w._remove(9901)
	_check(links.version == v_before, "unrelated entities do not bump RoboportLinks.version")

	var was_edge: bool = RoboportLinks.coverage_edge
	var was_thin: bool = RoboportLinks.coverage_edge_thin
	RoboportLinks.coverage_edge = true
	RoboportLinks.coverage_edge_thin = false

	var t0 := Time.get_ticks_usec()
	var net1: Dictionary = links.hover_network(1001, Vector2(20, 20), 25.0, [], 55.0)
	var cold_us := Time.get_ticks_usec() - t0
	var marks1: Array = net1.get("marks", [])
	var lines1: Array = net1.get("line_marks", [])
	var log_edge: Array = []
	var con_edge: Array = []
	var con_fill: Array = []
	for m: Dictionary in marks1:
		if m["c"] == CursorOverlay.LOGISTIC_EDGE:
			log_edge = m["rects"]
		elif m["c"] == CursorOverlay.CONSTRUCTION_EDGE:
			con_edge = m["rects"]
		elif m["c"] == CursorOverlay.CONSTRUCTION_FILL:
			con_fill = m["rects"]
	var expect_log_edge := 650.0 * 650.0 - (650.0 - 0.7) * (650.0 - 0.7)
	var expect_con_edge := 710.0 * 710.0 - (710.0 - 0.7) * (710.0 - 0.7)
	var expect_con_fill := 710.0 * 710.0 - 650.0 * 650.0
	_check(absf(_area(log_edge) - expect_log_edge) < 1.0 and not _has_overlap(log_edge)
		and absf(_area(con_edge) - expect_con_edge) < 1.0 and not _has_overlap(con_edge)
		and absf(_area(con_fill) - expect_con_fill) < 1.0 and lines1.size() == 930,
		"256-roboport grid native coverage & links (cold=%.2fms, lines=%d)" % [cold_us / 1000.0, lines1.size()])
	_check(cold_us < 100000, "256-roboport cold hover completes well under 100ms (%.2fms)" % [cold_us / 1000.0])

	var t1 := Time.get_ticks_usec()
	var net2: Dictionary = links.hover_network(1256, Vector2(620, 620), 25.0, [], 55.0)
	var hot_us := Time.get_ticks_usec() - t1
	var net3: Dictionary = links.hover_network(1001, Vector2(20, 20), 25.0, [Vector2(60, 20), Vector2(20, 60)], 55.0)
	_check(is_same(net1["marks"], net2["marks"]) and is_same(net1["marks"], net3["marks"]) and hot_us < 5000,
		"same-network roboport & rn arrival hit component cache (hot=%.2fms)" % [hot_us / 1000.0])

	var overlay = CursorOverlay.new()
	root.add_child(overlay)
	overlay.show_marks(marks1 + lines1)
	var shown_ok: bool = overlay._areas.visible and overlay._area_edges.visible and overlay._areas_mesh.get_surface_count() == 1
	overlay.show_marks([])
	var cleared_ok: bool = not overlay._areas.visible and overlay._areas_mesh.get_surface_count() == 0
	overlay.show_marks((net2["marks"] as Array) + (net2["line_marks"] as Array))
	var cached_mesh_ok: bool = overlay._areas.visible and overlay._area_edges.visible and overlay._areas_mesh.get_surface_count() == 1
	_check(shown_ok and cleared_ok and cached_mesh_ok,
		"CursorOverlay caches area meshes across hover-out/hover-in while clearing hidden surfaces")

	RoboportLinks.coverage_edge = was_edge
	RoboportLinks.coverage_edge_thin = was_thin
	overlay.free()
	var orphans: Array = w.chunks.values().duplicate()
	links.clear()
	links.world = null
	w.free()
	for cv in orphans:
		if is_instance_valid(cv):
			cv.free()
	await process_frame


func _test_map_vehicles() -> void:
	var m = UiModel.new()
	var names := {11: "locomotive", 12: "cargo-wagon", 13: "car", 14: "spidertron"}
	m.entity_name = func(id: int) -> String: return str(names.get(id, ""))
	var here: int = m.shown_surface()
	var car_row := [-5 * 256, 4 * 256, 250, 2 * 256, 360, 13]
	var spider_row := [3 * 256, -3 * 256, 0, 360, 360, 14]
	m.handle({"t": "mtr", "si": here, "part": 1, "parts": 2, "l": [256, 512, 250, 1485, 460, 0xEB1200], "lp": [11]})
	m.handle({"t": "mtr", "si": here, "part": 2, "parts": 2, "l": [2048, 512, 250, 1485, 460, 0x9A9A9A], "lp": [12],
		"v": car_row + spider_row})
	_check(m.map_trains.size() == 12 and m.map_train_protos == PackedInt32Array([11, 12]) and m.map_vehicles.size() == 12,
		"mtr: lp per carriage across parts and v from the last part are kept: %s %s" % [m.map_train_protos, m.map_vehicles])
	var older = UiModel.new()
	older.handle({"t": "mtr", "si": here, "part": 1, "parts": 1, "l": [256, 512, 250, 1485, 460, 0xEB1200]})
	_check(older.map_train_protos.is_empty() and older.map_vehicles.is_empty() and older.map_trains.size() == 6,
		"an older bridge's mtr (no lp, no v): carriages only")

	var layers = MapLayers.new()
	layers.model = m
	layers.size = Vector2(400, 400)
	root.add_child(layers)
	await process_frame
	var was: bool = MapLayers.map_vehicles_on
	MapLayers.map_vehicles_on = true
	layers.redraw(Vector2.ZERO, 8.0)
	await process_frame
	await process_frame
	var pictures: bool = MapLayers.minimap_texture("locomotive") != null and MapLayers.minimap_texture("spidertron") != null
	var drawn: Array = layers.vehicles_drawn
	if pictures:
		_check(drawn == [0, 3, 1], "carriages and the spidertron by their minimap pictures, the car as a box: %s" % [drawn])
	else:
		print("(no Factorio install found: carriages fall back to their colour, the spidertron to a box)")
		_check(drawn == [2, 0, 2], "without an install: carriages in their colour, the car and spidertron as boxes: %s" % [drawn])
	# Rows past 255 come back by their index through batch_trains's colour slot.
	var many: Array = []
	for i in 300:
		many.append_array([(i % 20) * 256, floori(i / 20.0) * 256, 0, 2 * 256, 360, 13])
	m.handle({"t": "mtr", "si": here, "part": 1, "parts": 1, "l": [], "lp": [], "v": many})
	layers.redraw(Vector2(10, 7), 8.0)
	await process_frame
	await process_frame
	_check(layers.vehicles_drawn == [0, 0, 300], "300 cars all drawn as boxes (indices past 255): %s" % [layers.vehicles_drawn])
	# --map-vehicles=off: the old rectangles only, no other vehicles.
	MapLayers.map_vehicles_on = false
	m.handle({"t": "mtr", "si": here, "part": 1, "parts": 1, "l": [256, 512, 250, 1485, 460, 0xEB1200], "lp": [11], "v": car_row})
	layers.vehicles_drawn = [0, 0, 0]
	layers.redraw(Vector2.ZERO, 8.0)
	await process_frame
	await process_frame
	_check(layers.vehicles_drawn == [0, 0, 0] and int(layers.drawn.get("trains", 0)) > 0,
		"--map-vehicles=off draws the trains layer the old way")
	MapLayers.map_vehicles_on = was
	layers.queue_free()
