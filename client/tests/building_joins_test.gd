extends SceneTree
## Nauvis review, group builds: heat joints and buffer stops (building_joins.gd, BuildingJoinsNative), flipped
## buildings (mirrored_models.gd), wrecks under ghosts (ghosts.gd), pumps' arms (wagon_arms.gd), robots' doors
## (movers.gd robot_at_work), all on made-up records.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/building_joins_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")

var WorldMirror: Script
var Joins: Script
var Mirrored: Script
var ModelLibrary: Script
var fails := 0
var checks := 0
var _unit := 100

const PROTOS := [
	[1, "heat-pipe", "heat-pipe", -0.3, -0.3, 0.3, 0.3, 1, 1, 1, 1, 1],
	[2, "nuclear-reactor", "reactor", -2.2, -2.2, 2.2, 2.2, 1, 1, 1, 5, 5],
	[3, "heat-exchanger", "boiler", -1.3, -0.8, 1.3, 0.8, 1, 1, 1, 3, 2],
	[4, "straight-rail", "straight-rail", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 2, 2],
	[5, "curved-rail-a", "curved-rail-a", -1.0, -2.0, 1.0, 2.0, 1, 1, 1, 2, 4],
	[6, "pumpjack", "mining-drill", -1.2, -1.2, 1.2, 1.2, 1, 1, 1, 3, 3],
	[7, "pump", "pump", -0.3, -0.9, 0.3, 0.9, 1, 1, 1, 1, 2],
	[8, "entity-ghost", "entity-ghost", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1],
	[9, "gun-turret-remnants", "corpse", -0.7, -0.7, 0.7, 0.7, 1, 1, 1, 2, 2],
	[10, "gun-turret", "ammo-turret", -0.7, -0.7, 0.7, 0.7, 1, 1, 1, 2, 2],
	[11, "logistic-robot", "logistic-robot", 0.0, 0.0, 0.0, 0.0, 1, 1, 1, 1, 1],
	[12, "pipe", "pipe", -0.3, -0.3, 0.3, 0.3, 1, 1, 1, 1, 1],
	[13, "elevated-straight-rail", "elevated-straight-rail", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 2, 2],
	[14, "rail-ramp", "rail-ramp", -1.6, -7.6, 1.6, 7.6, 1, 1, 1, 4, 16],
]
const REACTOR_HC := [[-2, -2, 0], [0, -2, 0], [2, -2, 0], [2, -2, 4], [2, 0, 4], [2, 2, 4], [2, 2, 8], [0, 2, 8], [-2, 2, 8],
	[-2, 2, 12], [-2, 0, 12], [-2, -2, 12]]


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	TestEnv.isolate("building-joins")
	_run.call_deferred()


func _run() -> void:
	WorldMirror = load("res://scripts/world/world.gd")
	Joins = load("res://scripts/world/building_joins.gd")
	Mirrored = load("res://scripts/world/mirrored_models.gd")
	ModelLibrary = load("res://scripts/world/model_library.gd")
	check(ClassDB.class_exists(&"BuildingJoinsNative"), "the library has BuildingJoinsNative")
	_test_heat()
	_test_rails()
	await _test_mirrored()
	_test_covers_flipped()
	await _test_wrecks()
	_test_arms()
	_test_doors()
	await _test_predicted()
	_test_arrows()
	await _test_ghost_pictures()
	_test_held_pictures()
	_test_wreck_tones()
	print("building_joins_test: %s (%d checks, %d failed)" % ["PASS" if fails == 0 else "FAIL", checks, fails])
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if fails == 0 else 1)


func _world(loaded: Array = [Vector2i(0, 0)], with_eprops := true) -> Node3D:
	var w: Node3D = WorldMirror.new()
	w.set_process(false)
	root.add_child(w)
	w.protos.add_entities(PROTOS)
	for c: Vector2i in loaded:
		_chunk(w, c)
	if with_eprops:
		w.fluid_ports_from(_eprops())
	return w


func _eprops() -> Dictionary:
	return {1: {"x": {"hc": [[0, 0, 0], [0, 0, 4], [0, 0, 8], [0, 0, 12]]}}, 2: {"x": {"hc": REACTOR_HC}},
		3: {"x": {"hc": [[0, 0.5, 8]]}}, 6: {"x": {"fb": [[1, -1, 0, "o"]]}}}


func _chunk(w: Node3D, c: Vector2i, here := true) -> void:
	var cv: Node3D = load("res://scripts/world/chunk_view.gd").new()
	cv.coord = c
	cv.joins = w.joins
	cv.loaded = here
	w.chunks[c] = cv
	w.add_child(cv)


func _add(w: Node3D, proto: int, at: Vector2, dir := 0, extra: Variant = null) -> Object:
	_unit += 1
	w._add([_unit, proto, roundi(at.x * 256.0), roundi(at.y * 256.0), dir, extra] if extra != null
		else [_unit, proto, roundi(at.x * 256.0), roundi(at.y * 256.0), dir])
	return w.entities[_unit]


func _heat(r: Object) -> int:
	return (r.covers & Joins.HEAT_MASK) >> Joins.HEAT_SHIFT


func _open(r: Object) -> int:
	return (r.covers & Joins.RAIL_MASK) >> Joins.RAIL_SHIFT


func _test_heat() -> void:
	var w := _world()
	# As in the picture `nuclear-noon`: a reactor, a pipe from its east side, the third pipe under an exchanger.
	var reactor := _add(w, 2, Vector2(5.5, 5.5))
	var p1 := _add(w, 1, Vector2(8.5, 5.5))
	var p2 := _add(w, 1, Vector2(9.5, 5.5))
	var p3 := _add(w, 1, Vector2(10.5, 5.5))
	var ex := _add(w, 3, Vector2(10.5, 4.0))
	check(int(p1.extra.get("pc", 0)) == 10, "the first pipe joins the reactor and the next pipe: %s" % p1.extra.get("pc"))
	check(int(p2.extra.get("pc", 0)) == 10, "the middle one its two pipes: %s" % p2.extra.get("pc"))
	check(int(p3.extra.get("pc", 0)) == 9, "the last the exchanger above and the pipe behind: %s" % p3.extra.get("pc"))
	check(_heat(reactor) == 1 << 4, "the reactor's east middle connection is joined: %d" % _heat(reactor))
	check(_heat(ex) == 1, "the exchanger's connection is joined")
	var second := _add(w, 2, Vector2(5.5, 10.5))
	check(_heat(reactor) == (1 << 4) | (1 << 6) | (1 << 7) | (1 << 8) and _heat(second) == 7,
		"neighbouring reactors join at three connections: %d %d" % [_heat(reactor), _heat(second)])
	w._remove(ex.key)
	check(int(p3.extra.get("pc", 0)) == 8, "the exchanger gone, the pipe ends: %s" % p3.extra.get("pc"))
	w._remove(second.key)
	check(_heat(reactor) == 1 << 4, "the second reactor gone, its joints too")
	# An exchanger facing east has its connection on the west side.
	var turned := _add(w, 3, Vector2(20.0, 20.5), 4)
	var pipe := _add(w, 1, Vector2(18.5, 20.5))
	check(_heat(turned) == 1 and int(pipe.extra.get("pc", 0)) == 2, "a turned exchanger is joined where its connection is now: %d %s"
		% [_heat(turned), pipe.extra.get("pc")])
	check(w.joins.heat_sides(Vector2i(5, 2)) == 4, "a heat pipe planned over the reactor would join it: %d" % w.joins.heat_sides(Vector2i(5, 2)))
	# What is drawn on the reactor: a straight pipe through the joined connection's tile.
	var drawn: Array = w.joins.pieces(reactor, w.protos.entity(2))
	check(drawn.size() == 1 and drawn[0][0] == "heat-pipe-straight-horizontal" and drawn[0][1].origin.is_equal_approx(Vector3(7.5, 0, 5.5)),
		"the reactor's joined side shows a pipe to its edge: %s" % [drawn])
	# The prototypes' connections come after the first chunks.
	var late := _world([Vector2i(0, 0)], false)
	var r2 := _add(late, 2, Vector2(5.5, 5.5))
	var p4 := _add(late, 1, Vector2(8.5, 5.5))
	check(int(p4.extra.get("pc", -1)) == 0 and _heat(r2) == 0, "before eprops only heat pipes join")
	late.fluid_ports_from(_eprops())
	check(int(p4.extra.get("pc", -1)) == 8 and _heat(r2) == 1 << 4, "with them the pipe joins the reactor")
	w.free()
	late.free()


func _settle(w: Node3D) -> void:
	w.joins.step(1.0)


func _test_rails() -> void:
	var w := _world([Vector2i(0, 0)])
	var a := _add(w, 4, Vector2(9, 9))
	var b := _add(w, 4, Vector2(9, 11))
	_settle(w)
	check(_open(a) == 1 and _open(b) == 2, "two rails in line: one open end each, the outer ones: %d %d" % [_open(a), _open(b)])
	var c := _add(w, 5, Vector2(9, 6))  # a curve: its south end (0, 2) meets the first rail's north end
	_settle(w)
	check(_open(a) == 0 and _open(c) == 2, "a curve joined on: %d, %d" % [_open(a), _open(c)])
	var stops: Array = w.joins.pieces(c, w.protos.entity(5))
	check(stops.size() == 1 and stops[0][0] == "rail-ending" and (stops[0][1] as Transform3D).origin.is_equal_approx(Vector3(8, 0, 3)),
		"its other end gets the stop: %s" % [stops])
	var out: Vector3 = (stops[0][1] as Transform3D).basis * Vector3.FORWARD
	check(out.is_equal_approx(Vector3(-1, 0, -2).normalized()), "turned as the curve runs on: %s" % out)
	w._remove(b.key)
	_settle(w)
	check(_open(a) == 2, "a rail taken away leaves its neighbour's end open")
	var up := _add(w, 13, Vector2(9, 13))
	var under := _add(w, 4, Vector2(9, 15))
	_settle(w)
	check(_open(up) == 3 and _open(under) == 3, "an elevated rail doesn't join the one on the ground: %d %d" % [_open(up), _open(under)])
	check(w.joins.pieces(up, w.protos.entity(13))[0][0] == "elevated-rail-ending", "and has its own stop")
	# At the edge of what is here: nothing until the next chunk has come, then only if it holds no rail.
	var edge := _add(w, 4, Vector2(31, 21), 4)
	_settle(w)
	check(_open(edge) == 2, "no stop towards a chunk that isn't here: %d" % _open(edge))
	_chunk(w, Vector2i(1, 0), false)
	_settle(w)
	check(_open(edge) == 2, "asked for, not come: none")
	w.protos.add_tiles([[0, "grass-1", 80, 90, 50]])
	w.handle({"t": "chunk", "cx": 1, "cy": 0, "rs": 1, "rv": 1, "n": 1, "parts": 1, "tiles": [0, 1024]})
	_settle(w)
	check(_open(edge) == 2, "its ground here, its buildings on their way: none")
	w.handle({"t": "ents", "cx": 1, "cy": 0, "part": 1, "parts": 1, "e": []})
	_settle(w)
	check(_open(edge) == 3, "the chunk here whole, without a rail: a stop: %d" % _open(edge))
	var over := _add(w, 4, Vector2(33, 21), 4)
	_settle(w)
	check(_open(edge) == 2 and _open(over) == 1, "a rail in it: none: %d %d" % [_open(edge), _open(over)])
	w._left_with_chunk(over.key, over)
	w.entities.erase(over.key)
	w.chunks[Vector2i(1, 0)].free()
	w.chunks.erase(Vector2i(1, 0))
	_settle(w)
	check(_open(edge) == 2, "the chunk gone again: still none: %d" % _open(edge))
	# A ghost rail neither closes nor gets an end.
	w._add([_unit + 1, 8, 9 * 256, 17 * 256, 0, {"gh": 4}])
	_settle(w)
	check(_open(under) == 3, "a planned rail closes no end")
	# Every kind and direction: two ends, and each end meets some rail facing back.
	for kind: String in Joins.RAIL_KINDS:
		var n := 0
		for dir in 16:
			var ends: Array = Joins.ends_of(kind, dir)
			check(ends.is_empty() or ends.size() == 2, "%s/%d has two ends or isn't built that way" % [kind, dir])
			n += 1 if ends.size() == 2 else 0
		check(n >= 4, "%s: %d directions known" % [kind, n])
	w.free()


func _until_ready(proto: String, type: String, extra: Dictionary, dir := 0) -> bool:
	var until := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < until:
		if ModelLibrary.entity_ready(proto, type, extra, dir):
			return true
		ModelLibrary.poll()
		await process_frame
	return false


func _verts(mesh: Mesh) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in mesh.get_surface_count():
		out.append_array(mesh.surface_get_arrays(i)[Mesh.ARRAY_VERTEX])
	return out


## The share of triangles wound to face the way their normals point.
func _facing(mesh: Mesh) -> float:
	var good := 0
	var all := 0
	for i in mesh.get_surface_count():
		var a := mesh.surface_get_arrays(i)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var n: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
		var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		for t in range(0, idx.size() - 2, 3):
			var face := (v[idx[t + 2]] - v[idx[t]]).cross(v[idx[t + 1]] - v[idx[t]])
			if face.length() < 1e-7:
				continue
			all += 1
			if face.dot(n[idx[t]] + n[idx[t + 1]] + n[idx[t + 2]]) > 0.0:
				good += 1
	return float(good) / maxf(all, 1.0)


func _test_mirrored() -> void:
	var m := Transform3D(Basis.from_scale(Vector3(-1, 1, 1)), Vector3.ZERO)
	for row: Array in [["pumpjack", "mining-drill"], ["burner-mining-drill", "mining-drill"], ["recycler", "furnace"]]:
		var name: String = row[0]
		check(await _until_ready(name, row[1], {}) and await _until_ready(name, row[1], {"mi": 1}), "%s: both models are made" % name)
		for dir: int in [0, 4, 8, 12]:
			await _until_ready(name, row[1], {}, dir)
			await _until_ready(name, row[1], {"mi": 1}, dir)
			var plain: Array = ModelLibrary.resolve_entity(name, row[1], {}, dir)
			var flipped: Array = ModelLibrary.resolve_entity(name, row[1], {"mi": 1}, dir)
			check(flipped[1] != null and flipped[1] != plain[1], "%s/%d: a mesh of its own" % [name, dir])
			if flipped[1] == null:
				continue
			var x0: Transform3D = ModelLibrary.placed(name, row[1], dir, {}, Vector3.ZERO)
			var x1: Transform3D = ModelLibrary.placed(name, row[1], dir, {"mi": 1}, Vector3.ZERO)
			check(x1.basis.determinant() > 0.0, "%s/%d: only turned, never inside out" % [name, dir])
			# Mirrored across the way it faces: what the game does with its connections.
			var face := Transform3D(Basis(Vector3.UP, -float(dir) / 16.0 * TAU), Vector3.ZERO)
			var across := face * m * face.affine_inverse()
			var v0 := _verts(plain[1])
			var v1 := _verts(flipped[1])
			var off := 0.0
			for i in range(0, v0.size(), 7):
				off = maxf(off, (across * (x0 * v0[i])).distance_to(x1 * v1[i]))
			check(v0.size() == v1.size() and off < 0.001, "%s/%d: every point on the mirrored side: off by %f" % [name, dir, off])
			check(absf(_facing(flipped[1]) - _facing(plain[1])) < 0.001, "%s/%d: its faces look outwards as before: %f %f"
				% [name, dir, _facing(plain[1]), _facing(flipped[1])])
			var p0: Array = plain[2]
			var p1: Array = flipped[2]
			check(p0.size() == p1.size(), "%s/%d: as many moving parts" % [name, dir])
			for i in mini(p0.size(), p1.size()):
				_same_motion(name, p0[i], p1[i], m)
	var chest: Array = ModelLibrary.entity_models("steel-chest", "container", {"mi": 1})
	check(chest == ModelLibrary.entity_models("steel-chest", "container", {}), "a building without mirrored pictures keeps its model: %s" % [chest])
	var Ghosts: Script = load("res://scripts/world/ghosts.gd")
	var flip := Basis.from_scale(Vector3(-1, 1, 1))
	var preview: Array = Ghosts.ghost_pieces("pumpjack", "mining-drill", {}, 0, Vector2.ZERO, 0, flip)
	check(not preview.is_empty() and preview[0][0] == ModelLibrary.mesh_for_entity("pumpjack", "mining-drill", {"mi": 1})
		and (preview[0][1] as Transform3D).basis.determinant() > 0.0, "the build preview shows the same mirrored model")


## A part's motion at a third of its way: the mirrored part's point is the plain part's, mirrored.
func _same_motion(name: String, a: Object, b: Object, m: Transform3D) -> void:
	if a == b:
		check(a.upright, "%s %s: only an upright part is shared" % [name, a.kind])
		return
	check(a.kind == b.kind and a.model == b.model, "%s: the same part" % name)
	if a.kind == "baked":
		var Ghosts: Script = load("res://scripts/world/ghosts.gd")
		var va := _verts(Ghosts.skinned_part_mesh(a))
		var vb := _verts(Ghosts.skinned_part_mesh(b))
		var off := 0.0
		for i in range(0, va.size(), 11):
			off = maxf(off, (m * va[i]).distance_to(vb[i]))
		check(off < 0.002, "%s: the animation's bones are mirrored: off by %f" % [name, off])
		var img: Image = b.bake["image"]
		check(img.get_height() == (a.bake["image"] as Image).get_height() and b.bake["tex"] != a.bake["tex"], "%s: a clip of its own" % name)
	elif not a.lit:
		var p := Vector3(0.31, 0.7, -0.42)
		var at: Vector3 = m * ((a.turned(1.1) as Transform3D) * p)
		check(at.distance_to((b.turned(1.1) as Transform3D) * (m * p)) < 0.001, "%s %s: it moves mirrored" % [name, a.kind])


func _test_covers_flipped() -> void:
	var w := _world()
	# A pumpjack's pipe leaves north on the right; flipped, on the left.
	var plain := _add(w, 6, Vector2(5.5, 5.5), 0, {"fa": 1})  # (fa: there is oil in it)
	var flipped := _add(w, 6, Vector2(15.5, 5.5), 0, {"mi": 1, "fa": 1})
	check(w._port_tiles_of(plain)[0][1] == Vector2i(6, 3) and w._port_tiles_of(flipped)[0][1] == Vector2i(14, 3),
		"a flipped pumpjack's pipe leaves on the other side: %s %s" % [w._port_tiles_of(plain), w._port_tiles_of(flipped)])
	var east := _add(w, 6, Vector2(25.5, 5.5), 4, {"mi": 1})
	check(w._port_tiles_of(east)[0][1] == Vector2i(27, 4), "and turned with it: %s" % [w._port_tiles_of(east)])
	w._flush_joins()  # (the covers are worked out once a message)
	check(flipped.covers & 1 == 1, "nothing there: its cover")
	_add(w, 12, Vector2(14.5, 3.5), 0, {"pc": 4})
	w._flush_joins()
	check(flipped.covers & 1 == 0 and plain.covers & 1 == 1, "a pipe there: none")
	w.free()


func _test_wrecks() -> void:
	var w := _world()
	var Ghosts: Script = load("res://scripts/world/ghosts.gd")
	var g: Node3D = Ghosts.new()
	g.world = w
	root.add_child(g)
	await _until_ready("gun-turret", "ammo-turret", {})
	w.handle({"t": "add", "e": [0, 9, 1280, 1280, 0, {"rm": 10}]})
	_unit += 1
	w.handle({"t": "add", "e": [_unit, 8, 1280, 1280, 0, {"gh": 10, "wk": 1}]})
	check(w.entities.size() == 2, "the ghost leaves its wreck lying: %d" % w.entities.size())
	g._rebuild(Vector2i.ZERO)
	var shown: Node3D = g._nodes.get(Vector2i.ZERO)
	check(shown != null and shown.get_child_count() == 1 and (shown.get_child(0) as MultiMeshInstance3D).multimesh.mesh == g._quad,
		"a ghost on its wreck is only a mark")
	for key in w.entities.keys():
		if w.entities[key].extra.has("rm"):
			w._remove(key)
	g._rebuild(Vector2i.ZERO)
	shown = g._nodes.get(Vector2i.ZERO)
	var quads := 0
	for n in shown.get_children():
		quads += 1 if (n as MultiMeshInstance3D).multimesh.mesh == g._quad else 0
	check(shown.get_child_count() > 0 and quads == 0, "its wreck gone, it is a ghost as any")
	g.free()
	w.free()


func _test_arms() -> void:
	var Arms: Script = load("res://scripts/world/wagon_arms.gd")
	# Each way a pump may reach out: where along the track its middle may be from a standing wagon's, by the numbers of
	# FluidWagonPrototype and pump-wagon-connector-graphics.lua (worked out apart from the code, tools/live asks the game).
	for row: Array in [[0, Vector2(0, -2), -3.875, 3.875], [4, Vector2(2, 0), -3.0, 4.5], [8, Vector2(0, 2), -3.625, 3.625], [12, Vector2(-2, 0), -3.0, 4.5]]:
		var dir: int = row[0]
		var over: Vector2 = row[1]
		var along := Vector2(1, 0) if over.x == 0.0 else Vector2(0, 1)
		var lo := INF
		var hi := -INF
		for i in range(-48, 49):
			var pump := Vector2(100, 100)
			var wagon := pump + over - along * (i / 8.0)
			var got: Array = Arms.reach_of(pump, dir, wagon, along)
			var back: Array = Arms.reach_of(pump, (dir + 8) % 16, wagon, along)
			check(got.is_empty() == back.is_empty() and (got.is_empty() or (got[0] == 1 and back[0] == -1 and got[2] == back[2])),
				"%d at %f: the pump's other end reaches the same" % [dir, i / 8.0])
			if not got.is_empty():
				lo = minf(lo, i / 8.0)
				hi = maxf(hi, i / 8.0)
				check((got[2] as Vector2).distance_to(got[1]) < 2.7, "%d at %f: the hose stays short: %.3f" % [dir, i / 8.0, (got[2] as Vector2).distance_to(got[1])])
		check(is_equal_approx(lo, row[2]) and is_equal_approx(hi, row[3]), "a pump facing %d reaches a wagon from %f to %f along it, not %f to %f"
			% [dir, row[2], row[3], lo, hi])
	check(Arms.reach_of(Vector2(10.5, 12.0), 4, Vector2(11.0, 10.0), Vector2(1, 0)).is_empty(), "one along the track reaches none")
	for name: String in ["rail-ending", "elevated-rail-ending"] + Arms.MODELS:
		check(ModelLibrary.mesh_for(name) != null, "the model %s is there" % name)
	# Up on elevated rails: only the ends the game has joined, whatever the picture's plane would say.
	for er: int in 4:
		for dir: int in [0, 4, 8, 12]:
			var out := Vector2(0, -1).rotated(dir * TAU / 16.0).round()
			var along := Vector2(-out.y, out.x)
			var up: Array = Arms.reach_up(Vector2(50, 50), dir, Vector2(50, 50) + out * 2.0 + along * 2.0, along, er)
			check(up.is_empty() == (er & 1 == 0) and (up.is_empty() or (up[0] == 1 and (up[2] as Vector2).is_equal_approx(Vector2(50, 50) + out * 2.0))),
				"a pump facing %d joined at %d: its arm to the valve before it: %s" % [dir, er, up])
	check(Arms.reach_up(Vector2(50, 50), 0, Vector2(50, 52), Vector2(1, 0), 2)[0] == -1, "and with its back")
	check(Arms.reach_up(Vector2(50, 50), 0, Vector2(56, 48), Vector2(1, 0), 1).is_empty(), "a wagon further along isn't at it")
	var high: Array = Arms.pose_at(Vector2(10.5, 11.0), Vector2(11, 10), 1.0, 4.5)
	var top: Vector3 = (high[1] as Transform3D) * Vector3(0, 0, -1)
	check(top.is_equal_approx(Vector3(11, 2.8 + 4.5, 10)) and (high[2] as Transform3D).origin.is_equal_approx(top)
		and is_equal_approx((high[0] as Transform3D).origin.y, 0.0), "the hose climbs to a wagon up there: %s" % top)
	_test_arm_up(Arms)
	var end: Array = Arms.pose_at(Vector2(10.5, 11.0), Vector2(11, 10), 1.0)
	var tip: Vector3 = (end[1] as Transform3D) * Vector3(0, 0, -1)
	check(Vector2(tip.x, tip.z).distance_to(Vector2(11, 10)) < 0.001 and absf((end[2] as Transform3D).origin.y - 2.8) < 0.001,
		"at the end the hose reaches over the valve: %s" % tip)
	var start: Array = Arms.pose_at(Vector2(10.5, 11.0), Vector2(11, 10), 0.0)
	check((start[0] as Transform3D).origin.y < -1.0, "folded, the post is down in the pump")
	var arms: Node3D = Arms.new()
	var other := Node3D.new()
	arms.world = other
	arms.movers = other
	arms._next = 5.0
	MomentHold.on = true
	arms._process(1.0)
	check(arms._next == 5.0, "the game paused by the Esc menu: the arms stand")
	MomentHold.on = false
	arms._process(1.0)
	check(arms._next == 4.0, "and go on after it")
	arms.free()
	other.free()


class Wagons extends Node:
	var rows: Array = []
	func fluid_wagons() -> Array:
		return rows


## A wagon that stands up there, a pump with and one without the game's word.
func _test_arm_up(Arms: Script) -> void:
	var w := _world()
	var wagons := Wagons.new()
	var arms: Node3D = Arms.new()
	arms.world = w
	arms.movers = wagons
	root.add_child(arms)
	arms.set_process(false)
	wagons.rows = [[1, Vector2(11, 10), Vector2(1, 0), 4.5]]
	var joined := _add(w, 7, Vector2(10.5, 12.0), 0, {"er": 1})
	_add(w, 7, Vector2(13.5, 12.0), 0)
	for i in 5:
		arms._look()
	check(arms._arms.size() == 1 and arms._arms.has([joined.key, 1]) and is_equal_approx(arms._arms[[joined.key, 1]]["high"], 4.5),
		"an elevated wagon: the joined pump alone reaches up: %s" % [arms._arms.keys()])
	wagons.rows = [[1, Vector2(11, 10), Vector2(1, 0), 0.0]]
	arms.reset()
	for i in 5:
		arms._look()
	check(arms._arms.size() == 2 and arms._arms.has([joined.key, 1]) and arms._arms[[joined.key, 1]]["high"] == 0.0,
		"on the ground both, as before: %s" % [arms._arms.keys()])
	arms.free()
	wagons.free()
	w.free()


func _test_doors() -> void:
	var movers: Node3D = load("res://scripts/world/movers.gd").new()
	var protos: RefCounted = load("res://scripts/world/protos.gd").new()
	protos.add_entities(PROTOS)
	movers.protos = protos
	root.add_child(movers)
	movers.set_process(false)
	var port := Vector3(20, 0, 20)
	# A message as the bridge sends it, heard at tick `t`; the robot is then drawn at the leg's start.
	var fly := func(unit: int, t: int, from: Vector2, to: Vector2, flags: int, next := Vector2.ZERO) -> void:
		movers.handle_robots({"t": "rb", "part": 1, "parts": 1, "k": t, "u": [unit, 11, t, roundi(from.x * 256), roundi(from.y * 256),
			roundi(to.x * 256), roundi(to.y * 256), roundi(next.x * 256), roundi(next.y * 256), 250, flags]})
	var door := func() -> bool: return movers.robot_at_work(port, 3.0, 1.0, false)
	var lights := func() -> bool: return movers.robot_at_work(port, 3.0, 1.0, true)
	fly.call(1, 1, Vector2(20, 20), Vector2(5, 20), 0)
	check(door.call(), "a robot that appears at the hatch starts from it: open")
	# It takes something in the west and brings it east, over the port it came from.
	fly.call(1, 300, Vector2(5, 20), Vector2(60, 20), 0)
	fly.call(1, 600, Vector2(19.5, 20), Vector2(60, 20), 0)
	check(movers.robot_near(port, 3.0) and not door.call() and not lights.call(), "back over its own port on the way elsewhere: shut")
	fly.call(1, 700, Vector2(18, 20), Vector2(20, 20), 0)
	check(door.call(), "landing opens the door")
	fly.call(1, 800, Vector2(20, 20), Vector2(20, 20), 2)
	check(door.call() and not lights.call(), "still in the hatch: open")
	fly.call(1, 900, Vector2(18.5, 19), Vector2(18.5, 19), 2 | 256)
	check(lights.call() and not door.call(), "charging lights the points, no door")
	fly.call(1, 1000, Vector2(18, 20), Vector2(20, 20), 3)
	check(not door.call() and not lights.call(), "waiting to charge: neither")
	movers._remove_sim(1, true)
	# Two legs in one message, the first past the chest the second ends at.
	var chest := Vector3(20.5, 0, 20.5)
	fly.call(2, 1100, Vector2(20, 20), Vector2(60, 20.5), 32, Vector2(20.5, 20.5))
	check(not movers.robot_at_work(chest, 1.2, 0.6, false), "past the chest it brings something to later: shut")
	movers.clock.tick = movers._movers[2].sim_t_arr1 + 1.0
	check(movers._robot_for(movers._movers[2], Vector2(20.5, 20.5), 0.6, false), "on the leg that ends there: open")
	movers._remove_sim(2, true)
	movers.clock.tick = 1200.0
	movers._frame += 1  # (who is near what is worked out once a frame)
	fly.call(3, 1200, Vector2(19.8, 20.5), Vector2(20.5, 20.5), 32, Vector2(50, 20))
	check(movers.robot_at_work(chest, 1.2, 0.6, false), "a robot that takes from a chest opens its hatch")
	movers.free()


## The click's way to a flipped building drawn at once (drag_build.gd _predict): it was turned away before.
func _test_predicted() -> void:
	var text := FileAccess.get_file_as_string("res://scripts/player/drag_build.gd")
	var at := text.find("func _predict(")
	var after := text.find("\nfunc ", at + 5)
	var body := text.substr(at, after - at if after >= 0 else -1)
	check(not body.get_slice("return", 0).contains("build_mirror") and body.contains("look_turned, pi.build_mirror)"),
		"_predict lets a flipped building through and says it is flipped")
	var w := _world()
	var p: Node3D = load("res://scripts/world/predicted.gd").new()
	p.world = w
	root.add_child(p)
	await _until_ready("pumpjack", "mining-drill", {"mi": 1})
	check(p.build(w.protos.entity(6), Vector2(5.5, 5.5), 0, false, true) and p._pending[0].node.get_child(0).mesh
		== ModelLibrary.mesh_for_entity("pumpjack", "mining-drill", {"mi": 1}), "a flipped pumpjack just placed is the mirrored model")
	p.free()
	w.free()


## Arrows of flipped machines: a recycler's drop, a held pumpjack's pipe.
func _test_arrows() -> void:
	var Alt: Script = load("res://scripts/world/alt_arrows.gd")
	var Overlay: Script = load("res://scripts/player/cursor_overlay.gd")
	var x: Dictionary = Mirrored.props({"vp": [-0.35, -2.3], "fb": [[1, -1, 0, "o"]], "mr": 1})
	var drop: Array = Alt.arrows_for("furnace", {"vp": x["vp"]}, Vector2(10, 10), 0, 0)
	check(drop.size() == 1 and (drop[0][1] as Vector2).is_equal_approx(Vector2(10.35, 7.7)), "a flipped recycler drops on the other side: %s" % [drop])
	var Input_: Script = load("res://scripts/player/player_input.gd")
	var held: Array = Overlay.marks_for("mining-drill", Input_._flipped_pipes({"fb": [[1, -1, 0, "o"]], "mr": 1.0, "vp": [0, 0]}), Vector2(10.5, 10.5), 0, true)
	var arrows := held.filter(func(m: Dictionary) -> bool: return m.get("k") == "arrow")
	check(arrows.size() == 1 and (arrows[0]["at"] as Vector2).x < 10.0, "a held flipped pumpjack's pipe arrow is on the left: %s" % [arrows])


## A textured model's ghost carries its picture, one material for every ghost that shares it.
func _test_ghost_pictures() -> void:
	var w := _world()
	var g: Node3D = load("res://scripts/world/ghosts.gd").new()
	g.world = w
	root.add_child(g)
	await _until_ready("pumpjack", "mining-drill", {})
	var mesh: Mesh = ModelLibrary.mesh_for_entity("pumpjack", "mining-drill", {})
	var pictured := 0
	for i in mesh.get_surface_count():
		var own: Variant = g._picture_of(mesh.surface_get_material(i))
		pictured += 1 if own != null and own[0] != null else 0
	var dressed: Array = g._dress(mesh)
	var with := dressed.filter(func(d: Array) -> bool: return (d[1].next_pass as ShaderMaterial).get_shader_parameter("has_picture") == true)
	check(pictured == 0 or not with.is_empty(), "a model with %d textured surfaces has ghosts with its picture" % pictured)
	var twice: Array = g._dress(mesh)
	check(twice[0][0] == dressed[0][0] and twice[0][1] == dressed[0][1], "made once")
	var tris := func(m: Mesh) -> int:
		var n := 0
		for i in m.get_surface_count():
			n += (m.surface_get_arrays(i)[Mesh.ARRAY_INDEX] as PackedInt32Array).size()
		return n
	var all := 0
	for d: Array in dressed:
		all += tris.call(d[0])
	check(all == tris.call(mesh), "all of it is drawn: %d of %d" % [all, tris.call(mesh)])
	g.free()
	w.free()


## A model of three surfaces: one picture, another, and none (part colours only).
func _pictured_mesh() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	for i in 3:
		var arrays := BoxMesh.new().get_mesh_arrays()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var m := ShaderMaterial.new()
		m.shader = load("res://shaders/factorio_material.gdshader")
		if i < 2:
			var im := Image.create(4, 4, false, Image.FORMAT_RGB8)
			im.fill(Color.RED if i == 0 else Color.BLUE)
			m.set_shader_parameter("use_albedo_tex", true)
			m.set_shader_parameter("albedo_tex", ImageTexture.create_from_image(im))
			m.set_shader_parameter("albedo", Color.WHITE)
		mesh.surface_set_material(i, m)
	return mesh


## The build cursor and a held blueprint show the model's picture as the map's ghosts do, with one material a picture.
func _test_held_pictures() -> void:
	var Ghosts_: GDScript = load("res://scripts/world/ghosts.gd")
	var mesh := _pictured_mesh()
	var shared := ShaderMaterial.new()
	shared.shader = load("res://shaders/ghost.gdshader")
	shared.set_shader_parameter("tint", Color(0.1, 0.2, 0.3, 0.4))
	var made := {}
	var mi := MeshInstance3D.new()
	Ghosts_.hold(mi, mesh, shared, made)
	var a := mi.get_surface_override_material(0) as ShaderMaterial
	var b := mi.get_surface_override_material(1) as ShaderMaterial
	check(mi.mesh == mesh and mi.material_override == null and a != null and b != null and a != b, "in hand each surface has its own material")
	if a != null and b != null:
		check(a.get_shader_parameter("has_picture") == true and a.get_shader_parameter("tint") == Color(0.1, 0.2, 0.3, 0.4)
			and a.get_shader_parameter("picture") == (mesh.surface_get_material(0) as ShaderMaterial).get_shader_parameter("albedo_tex"),
			"with the surface's picture and the cursor's tint")
	check(mi.get_surface_override_material(2) == shared, "one without a picture the shared one")
	check(shared.get_shader_parameter("has_picture") != true, "which stays as it is")
	var second := MeshInstance3D.new()
	Ghosts_.hold(second, mesh, shared, made)
	check(second.get_surface_override_material(0) == a, "the next one held uses the same material")
	var plain := BoxMesh.new()
	Ghosts_.hold(mi, plain, shared, made)
	check(mi.mesh == plain and mi.material_override == shared, "a model without pictures: the shared material over all of it")
	Ghosts_.hold(mi, mesh, shared, made)
	check(mi.material_override == null and mi.get_surface_override_material(0) == a, "and back")
	mi.free()
	second.free()
	# The blueprint preview: one MultiMesh a picture, red in all of them where it can't be built.
	var bp: Node3D = load("res://scripts/player/blueprint_preview.gd").new()
	root.add_child(bp)
	var buf := PackedFloat32Array()
	for i in 2:
		buf.append_array(PackedFloat32Array([1, 0, 0, i * 3.0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]))
	bp._mm_of[mesh] = bp._add(mesh, buf, 2, bp._material)
	check(bp.get_child_count() == 3, "a model with two pictures and a plain part: three draws for all its copies (%d)" % bp.get_child_count())
	var pictures := 0
	for c: MultiMeshInstance3D in bp.get_children():
		var colour := (c.material_override as ShaderMaterial).next_pass as ShaderMaterial
		pictures += 1 if colour.get_shader_parameter("has_picture") == true else 0
		check(colour.get_shader_parameter("instance_tint") == true and colour.render_priority == bp.COLOR_PRIORITY
			and (c.material_override as ShaderMaterial).render_priority == bp.DEPTH_PRIORITY, "in two passes, told red one by one")
	check(pictures == 2, "two of them with their picture (%d)" % pictures)
	bp._tell(mesh, 1, Color(1, 0, 0, 0))
	if DisplayServer.get_name() == "headless":
		print("NOT CHECKED: red in every part (without a screen a copy's colour can't be read back)")
	for c: MultiMeshInstance3D in (bp.get_children() if DisplayServer.get_name() != "headless" else []):
		check(is_equal_approx(c.multimesh.get_instance_custom_data(1).r, 1.0) and is_zero_approx(c.multimesh.get_instance_custom_data(0).r),
			"red in every part, and only that copy")
	var before: int = bp.get_child_count()
	bp._add(plain, buf, 2, bp._material)
	check(bp.get_child_count() == before + 1 and (bp.get_child(before) as MultiMeshInstance3D).material_override == bp._material, "a plain model as before")
	bp.free()
	# The shader reads the picture in hand too, where the tint isn't the ghosts' blue.
	var code := FileAccess.get_file_as_string("res://shaders/ghost.gdshader")
	check(code.contains("has_picture && f3d_ghost_look > 0.0 ? part * 0.25 : part_own"), "ghost.gdshader shades by the picture in green and red")


## A white plate and a dark one beside it, 3 x 3 tiles each in 20 x 20 squares, one with a picture, one with plain paint.
## `gain`: the tone a pack gives the model (model_tint).
func _plates(gain := 1.0) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	for i in 2:
		var plane := PlaneMesh.new()
		plane.size = Vector2(3, 3)
		plane.subdivide_width = 19
		plane.subdivide_depth = 19
		plane.center_offset = Vector3(i * 3.0, 0.1, 0.0)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, plane.get_mesh_arrays())
		var m := ShaderMaterial.new()
		m.shader = load("res://shaders/factorio_material.gdshader")
		if i == 0:
			var im := Image.create(4, 4, false, Image.FORMAT_RGBA8)
			im.fill(Color.WHITE)
			var picture := ImageTexture.create_from_image(im)
			picture.set_meta(ModelTextures.SMALL_META, im)
			m.set_shader_parameter("use_albedo_tex", true)
			m.set_shader_parameter("albedo_tex", picture)
			m.set_shader_parameter("albedo", Color.WHITE)
			m.set_shader_parameter("modeller_tex", true)
		else:
			m.set_shader_parameter("albedo", Color(0.15, 0.15, 0.15))
		if gain != 1.0:
			m.set_shader_parameter("model_tint", Color(gain, gain, gain).linear_to_srgb())
		m.set_shader_parameter("metallic", 0.5)
		mesh.surface_set_material(i, m)
	return mesh


## How bright each plate of a wreck comes out as the material draws it (its colour, tint, soot and grime), darkest and
## lightest of the white one: [white, dark, darkest, lightest].
func _wrecked(mesh: ArrayMesh, tones: Dictionary, gain: float) -> Array:
	var broken := {}
	ModelLibrary._broken_arrays(ModelLibrary._surfaces_of(mesh), 0.1, 7, broken, tones)
	var own: Array = [1.0, Color(0.15, 0.15, 0.15).srgb_to_linear().r]
	var out: Array = [0.0, 0.0, 1.0, 0.0]
	for i in 2:
		var soot: PackedColorArray = broken[i][Mesh.ARRAY_COLOR]
		check(soot.size() == (broken[i][Mesh.ARRAY_VERTEX] as PackedVector3Array).size(), "soot on every vertex")
		var held := float(tones["rows"][i][0][5])
		var drawn: PackedInt32Array = broken[i][Mesh.ARRAY_INDEX]  # (pieces broken off are still among the vertices)
		for v in drawn:
			var shown: float = float(own[i]) * gain * soot[v].r * held
			out[i] += shown / drawn.size()
			if i == 0:
				out[2] = minf(out[2], shown)
				out[3] = maxf(out[3], shown)
	return out


## A wreck is as dark as Factorio's remnants of the building, a pale plate too (data/remnant_tones.json).
func _test_wreck_tones() -> void:
	var gun: float = ModelLibrary.remnant_tone("gun-turret")
	var other: float = ModelLibrary.remnant_tone("a-mod's-building")
	check(other > 0.06 and other < 0.11 and gun != other, "a mod's building gets the middle one (%.3f, the gun turret's %.3f)" % [other, gun])
	check(is_equal_approx(ModelLibrary.remnant_tone("pipe-organ"), other), "also when its name begins like one of Factorio's")
	var target: float = gun * ModelLibrary.SOOT_TOP
	# A model as its file is, one a pack's tone makes much brighter and one it makes darker: the wreck is the same.
	for gain: float in [1.0, 2.7, 0.6]:
		var mesh := _plates(gain)
		var tones: Dictionary = ModelLibrary._tones_of(mesh, "gun-turret")
		check(not tones.is_empty(), "the library makes the soot")
		if tones.is_empty():
			return
		check(is_equal_approx(float(tones["target"]), target) and (tones["rows"] as Array).size() == 2, "both materials looked at")
		var got := _wrecked(mesh, tones, gain)
		var whole: float = (float(got[0]) + float(got[1])) * 0.5
		check(absf(whole - target) < target * 0.25, "tone %.1f: the whole wreck is as bright as Factorio's: %.3f of %.3f" % [gain, whole, target])
		check(float(got[0]) < target * 2.2 and got[0] > got[1], "the white plate is dark too, though lighter than the dark one: %.3f and %.3f" % [got[0], got[1]])
		check(float(got[3]) > float(got[2]) * 2.0, "and not of one shade: %.3f to %.3f" % [got[2], got[3]])
	var plates := _plates()
	var burnt := ModelLibrary._burnt(plates.surface_get_material(0)) as ShaderMaterial
	check(burnt != plates.surface_get_material(0) and burnt.get_shader_parameter("vertex_data") == 1.0
		and is_equal_approx(float(burnt.get_shader_parameter("metallic")), 0.1), "its material shows the soot and shines no more")
	check(burnt.get_shader_parameter("part_light") == Vector2.ONE and burnt.get_shader_parameter("modeller_tex") == false,
		"and lights painted and pictured pieces alike, whatever way they face")
	ModelLibrary.wreck_tones = false
	check(ModelLibrary._tones_of(plates, "gun-turret").is_empty(), "--wreck-tones=old: no soot")
	var broken := {}
	ModelLibrary._broken_arrays(ModelLibrary._surfaces_of(plates), 0.1, 7, broken, {})
	check(broken[0][Mesh.ARRAY_COLOR] == null or (broken[0][Mesh.ARRAY_COLOR] as PackedColorArray).is_empty(), "the arrays as they were")
	ModelLibrary.wreck_tones = true
