extends Node
## What the asteroid collectors' arms (collectors.gd, CollectorArmsNative) cost the main thread a frame, without a
## window. Two parts:
##   scene:    `--collectors=12,50` collectors of 4 arms, moved by the world's own animator (anim.gd), nothing else in the
##             world, 140 drifting asteroid chunks sent six times a second: "busy" (arms fetching chunks), "waiting"
##             (chunks there, but none the filters take), "still" (no chunks). Fixed steps of 1/60 s, so every run and
##             every build does the same work.
##   backdrop: `--backdrop=<abs .json>` a menu recording played by menu_background.gd at full speed for `--seconds=9`:
##             everything's _process in a frame (not the wait for the frame cap), and the arms' share of it (world.gd
##             prof, anim_collectors).
##   godot --headless --audio-driver Dummy --path client --log-file <abs-log> res://tests/collector_arms_bench.tscn \
##       -- [--collectors=12,50] [--frames=300] [--backdrop=<abs .json>] [--seconds=9] [--collector-cache=off]

const World := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const Anim := preload("res://scripts/world/anim.gd")
const Collectors := preload("res://scripts/world/collectors.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const TestEnv := preload("res://tests/test_env.gd")

const DT := 1.0 / 60.0
const CHUNKS := 140
const NAMES := ["metallic-asteroid-chunk", "carbonic-asteroid-chunk", "oxide-asteroid-chunk"]


class Chunks:
	signal asteroid_chunks_changed
	var asteroid_chunks: Array = []
	var asteroid_chunks_msec := 0


## Notes when its turn in the frame's _process comes: one before everything else, one after.
class Stamp extends Node:
	var at := 0

	func _process(_delta: float) -> void:
		at = Time.get_ticks_usec()


var _frames := 300
var _seconds := 9.0


func _ready() -> void:
	TestEnv.isolate("collector_arms_bench")
	_run.call_deferred()


func _run() -> void:
	var counts := "12,50"
	var backdrop := ""
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--collectors="):
			counts = a.get_slice("=", 1)
		elif a.begins_with("--frames="):
			_frames = maxi(60, int(a.get_slice("=", 1)))
		elif a.begins_with("--backdrop="):
			backdrop = a.get_slice("=", 1)
		elif a.begins_with("--seconds="):
			_seconds = float(a.get_slice("=", 1))
	Engine.max_fps = 0
	for n: String in counts.split(",", false):
		for mode: String in ["busy", "waiting", "still"]:
			await _scene(int(n), mode)
	if backdrop != "":
		await _backdrop(backdrop)
	TestEnv.clean()
	get_tree().quit(0)


## Rows of collectors 6 tiles apart round the origin, facing the four ways in turn.
func _scene(n: int, mode: String) -> void:
	seed(7)
	var world := World.new()
	add_child(world)
	world.set_process(false)
	world.animator.set_process(false)
	var model := Chunks.new()
	var layer := Collectors.new()
	layer.model = model
	layer.world = world
	add_child(layer)
	layer.set_process(false)
	world.animator.collectors = layer
	var per_chunk := {}
	var rows: Array = []
	var across := ceili(sqrt(n * 1.6))
	for i in n:
		var at := Vector3((i % across - across / 2) * 6.0 + 1.5, 0.0, (i / across - n / across / 2) * 6.0 + 1.5)
		var base := Transform3D(Basis(Vector3.UP, -(i % 4) * PI / 2.0), at)
		var c := Vector2i(floori(at.x / 32.0), floori(at.z / 32.0))
		if not per_chunk.has(c):
			per_chunk[c] = []
		per_chunk[c].append([1000 + i, base])
		rows.append([1000 + i, 4, 350, 1, [] if mode != "waiting" else ["promethium-asteroid-chunk"]])
	for c: Vector2i in per_chunk:
		var cv: ChunkView = world.chunks.get(c)
		if cv == null:
			cv = ChunkView.new()
			cv.coord = c
			world.chunks[c] = cv
			world.add_child(cv)
		for part: ModelLibrary.AnimPart in ModelLibrary.parts_for("asteroid-collector"):
			if not part.kind.begins_with(Anim.COLLECTOR_PREFIX):
				continue
			var group := Anim.Group.new()
			group.part = part
			group.mm = MultiMesh.new()
			group.mm.transform_format = MultiMesh.TRANSFORM_3D
			group.mm.use_custom_data = true
			group.mm.mesh = part.mesh
			group.mm.instance_count = per_chunk[c].size()
			for e: Array in per_chunk[c]:
				group.keys.append(e[0])
				group.units.append(e[0])
				group.bases.append(e[1])
				group.stateful.append(Anim.STATE_REPORTED)
				group.customs.append(Color(0, 0, 0, 1))
			Anim.place(group, world.animator, world.working)
			cv.anim_groups.append(group)
			cv.anim_tick_groups.append(group)
	layer.handle({"t": "acol", "l": rows})
	var rocks: Array = []
	for i in CHUNKS if mode != "still" else 0:
		rocks.append([NAMES[i % 3], Vector2(randf_range(-40, 40), randf_range(-30, 30)), Vector2(randf_range(-0.5, 0.5), 2.0)])
	var took: PackedFloat64Array = []
	var asked := 0
	for f in _frames + 30:
		await get_tree().process_frame
		var t0 := Time.get_ticks_usec()
		if f % 10 == 0:
			model.asteroid_chunks.clear()
			for r: Array in rocks:
				r[1] += r[2] / 6.0
				if r[1].y > 30.0:
					r[1].y -= 60.0
				model.asteroid_chunks.append({"name": r[0], "position": r[1], "velocity": r[2]})
			model.asteroid_chunks_msec = Time.get_ticks_msec()
			t0 = Time.get_ticks_usec()  # (the list itself is ui_model.gd's)
			model.asteroid_chunks_changed.emit()
		layer._process(DT)
		world.animator._process(DT)
		if f >= 30:
			took.append((Time.get_ticks_usec() - t0) / 1000.0)
			for u in n:
				asked += 1 if layer.arm_state(1000 + u, 3)[0] != "idle" else 0
	_say("%d collectors x 4 arms, %s" % [n, mode], took, "fourth arms out %.0f%% of the time" % (100.0 * asked / (n * _frames)))
	layer.queue_free()
	world.queue_free()
	await get_tree().process_frame


func _backdrop(path: String) -> void:
	var background: GDScript = load("res://scripts/menu/menu_background.gd")
	var settings: GDScript = load("res://scripts/menu/settings.gd")
	var kept := "user://bench-backdrop.json.gz"
	var f := FileAccess.open_compressed(kept, FileAccess.WRITE, FileAccess.COMPRESSION_GZIP)
	f.store_string(FileAccess.get_file_as_string(path))
	f.close()
	background.snapshot_path = kept
	settings.set_value("interface", "backdrop", "snapshot")
	Probing.on = true
	var menu: Node = background.new()
	add_child(menu)
	var until := Time.get_ticks_msec() + 12000
	while Time.get_ticks_msec() < until:  # models and the packing
		await get_tree().process_frame
	var frames: PackedFloat64Array = []
	var arms: PackedFloat64Array = []
	var first := Stamp.new()
	first.process_priority = -1000000
	var after := Stamp.new()
	after.process_priority = 1000000
	add_child(first)
	add_child(after)
	await get_tree().process_frame
	await get_tree().process_frame
	var end := Time.get_ticks_usec() + int(_seconds * 1e6)
	while Time.get_ticks_usec() < end:
		menu.world.prof.clear()
		await get_tree().process_frame
		frames.append((after.at - first.at) / 1000.0)  # (of the frame before, as is the arms' share)
		arms.append(int(menu.world.prof.get("anim_collectors", 0)) / 1000.0)
	_say("backdrop (%s), all of _process" % menu.source, frames, "")
	_say("backdrop, the arms in anim.gd", arms, "")
	menu.queue_free()


func _say(what: String, ms: PackedFloat64Array, more: String) -> void:
	var total := 0.0
	for m in ms:
		total += m
	var sorted := ms.duplicate()
	sorted.sort()
	print("COLLECTOR_ARMS %-42s mean %.3f ms  median %.3f  p95 %.3f  p99 %.3f  worst %.3f in frame %d of %d  %s" % [what, total / ms.size(),
		sorted[sorted.size() / 2], sorted[int(sorted.size() * 0.95)], sorted[int(sorted.size() * 0.99)], sorted[-1],
		ms.find(sorted[-1]), ms.size(), more])
