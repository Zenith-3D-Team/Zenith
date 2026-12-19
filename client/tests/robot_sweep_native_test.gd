extends SceneTree
## RobotSweepNative (lt-main-trim step 2): the simulated robots' grid sweep (who has gone quiet too long and is
## removed, where each recorded robot is now, which grid cell it is in, the remote view's fog) worked out on a C++
## copy of the sweep's state instead of the GDScript loop over every robot's Mover. A Movers layer is fed `rb`
## messages (robots joining, flying, some going quiet until they expire, some removed by `g`) and run for FRAMES
## frames with the fog on for a stretch; each frame's robot grid (cells and their robots), every mover's cell, fog
## flag and record, the units removed, and while the fog is on every robot's target, hashed. EXPECTED was taken with
## the GDScript sweep before the port; the C++ gives the same.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/robot_sweep_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")

const EXPECTED := "9e14441eef55ebc577faa7e1c4d83d95"
const ROBOTS := 300
const FRAMES := 700
const FOG_FROM := 200
const FOG_TO := 360


class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}

	func rail_height(_point: Vector2, was: float) -> float:
		return was


class StubFog extends Node3D:
	var on := false

	func hiding() -> bool:
		return on

	func seen(p: Vector2) -> bool:
		return (floori(p.x / 40.0) + floori(p.y / 40.0)) % 2 == 0


var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


## One round's robots: units 0..ROBOTS-1, a fifth left out each round, those from ROBOTS - 40 up quiet after frame
## 100 (they expire), each flying from where it is towards two points.
func _rb_list(round_no: int, frame: int) -> PackedInt32Array:
	var flat := PackedInt32Array()
	for i in ROBOTS:
		if (i + round_no) % 5 == 0 or (i >= ROBOTS - 40 and frame > 100):
			continue
		var state: int = [0, 0, 2, 3, 4, 1][(i + round_no) % 6]
		var flags: int = state | (8 if i % 7 == 0 else 0) | (32 if state == 0 and i % 3 == 0 else 0)
		var sx := (i % 30) * 2200 + round_no * 900
		var sy := (i / 30) * 2600 + 100
		flat.append_array([3000 + i, 1 + (i % 2), 100 + round_no * 6, sx, sy, sx + 9000 + i * 7, sy + 4000, sx + 15000, sy - 3000,
			(i * 37) % 1000, flags])
	return flat


func _frame_state(l: Node, fogging: bool) -> Array:
	var cells: Array = l._robot_grid.keys()
	cells.sort()
	var grid: Array = []
	for c: Vector2i in cells:
		var us: Array = []
		for m in (l._robot_grid[c] as Dictionary).keys():
			us.append(m.unit)
		us.sort()
		grid.append([c, us])
	var units: Array = l._movers.keys()
	units.sort()
	var ms: Array = []
	for u: int in units:
		var m = l._movers[u]
		var row := [u, m.cell, m.fogged, m.slot >= 0, m.recorded]
		if fogging and m.sim:
			row.append(m.target)
		ms.append(row)
	return [grid, ms]


func _initialize() -> void:
	NativeLibrary.ensure()
	var protos := ProtoDB.new()
	var names := ["logistic-robot", "construction-robot"]
	for i in names.size():
		var p := ProtoDB.EntityProto.new()
		p.id = i + 1
		p.name = names[i]
		p.type = names[i]
		protos.entities[p.id] = p
	for n: String in names:  # (a model for each, so the robots are dressed and drawn from records at once)
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
		ModelLibrary._cache[n] = am
	var world := StubWorld.new()
	root.add_child(world)
	var fog := StubFog.new()
	root.add_child(fog)
	var l: Node = Movers.new()
	l.protos = protos
	l.world = world
	l.fog = fog
	l.sim_budget = false
	Movers.dress_usec = 0
	root.add_child(l)
	l.set_process(false)
	await process_frame
	var out := PackedByteArray()
	var round_no := 0
	var sweep_us := 0
	var seen := {}
	var max_movers := 0
	for f in FRAMES:
		if f % 6 == 0:
			var msg := {"t": "rb", "k": 100 + round_no * 6, "part": 1, "parts": 1, "snap": 1 if round_no == 0 else 0, "sm": 1000,
				"u": _rb_list(round_no, f)}
			if round_no % 7 == 3:
				msg["g"] = PackedInt32Array([3000 + (round_no * 13) % (ROBOTS - 40)])
			l.handle_robots(msg)
			round_no += 1
		fog.on = f >= FOG_FROM and f < FOG_TO
		var t0 := Time.get_ticks_usec()
		l._process_movers(1.0 / 60.0)
		sweep_us += Time.get_ticks_usec() - t0
		for u in l._movers:
			seen[u] = true
		max_movers = maxi(max_movers, l._movers.size())
		out.append_array(var_to_bytes(_frame_state(l, fog.on)))
	var removed_total: int = seen.size() - l._movers.size()
	var bots := 0
	for m in l._movers.values():
		if m.bot != null and m.slot >= 0:
			bots += 1
	var got := out.hex_encode().md5_text()
	print("     digest %s; %d robots at most, %d left, %d removed, movers frame %.3f ms" % [got, max_movers, l._movers.size(), removed_total,
		sweep_us / 1000.0 / FRAMES])
	_check(max_movers > 200 and bots > 200 and l._robot_grid.size() > 10, "robots drawn from records flew over many grid cells (%d robots, %d cells)" % [bots, l._robot_grid.size()])
	_check(removed_total >= 40, "quiet robots expired and removed robots went (%d)" % removed_total)
	_check(got == EXPECTED, "%d frames: robot grid, cells, fog flags, records and targets as the GDScript sweep's" % FRAMES)
	l.queue_free()
	for n: String in names:
		ModelLibrary._cache.erase(n)
	print("robot_sweep_native_test: %s (%d failures)" % ["PASS" if _fails == 0 else "FAIL", _fails])
	quit(1 if _fails > 0 else 0)
